package main

import (
	"bufio"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func rulesFrom(t *testing.T, defaults, own string) *ruleSet {
	t.Helper()
	rs := &ruleSet{}
	rs.parse(strings.NewReader(defaults), true)
	rs.parse(strings.NewReader(own), false)
	return rs
}

func TestRules(t *testing.T) {
	rs := rulesFrom(t, "mode log\nallow registry.npmjs.org\nallow tracker.example.com\n",
		"mode enforce\nallow github.com\nallow *.github.com\nallow github.com:22\nallow db.example.com:5432\nallow any.example.com:*\ndeny tracker.example.com\ndeny *.evil.example\nport 3000\n")
	if rs.mode != "enforce" {
		t.Fatalf("mode from defaults must be ignored, got %q", rs.mode)
	}
	cases := []struct{ host, port, want string }{
		{"github.com", "443", "allow"},
		{"github.com", "80", "allow"},
		{"github.com", "22", "allow"},
		{"github.com", "8443", "unknown"},
		{"api.github.com", "443", "allow"},
		{"api.github.com", "22", "unknown"},
		{"notgithub.com", "443", "unknown"},
		{"github.com.evil.net", "443", "unknown"},
		{"db.example.com", "5432", "allow"},
		{"db.example.com", "443", "unknown"},
		{"any.example.com", "9", "allow"},
		{"registry.npmjs.org", "443", "allow"},
		{"tracker.example.com", "443", "deny"},
		{"a.evil.example", "443", "deny"},
		{"evil.example", "443", "unknown"},
	}
	for _, c := range cases {
		if got, _ := rs.decide(c.host, c.port); got != c.want {
			t.Errorf("%s:%s = %s, want %s", c.host, c.port, got, c.want)
		}
	}
	if len(rs.ports) != 1 || rs.ports[0] != 3000 {
		t.Errorf("ports = %v", rs.ports)
	}
}

func TestBrokenLinesNeverWiden(t *testing.T) {
	rs := &ruleSet{}
	errs := rs.parse(strings.NewReader("allow\nallow a b\nallow exa mple.com\nallow *\nallow *.*\nallow host:99999\nallow ho$t.com\npermit x.com\nallow 1.2.3.4:*\nallow *.1.2.3.4\nmode open\n"), false)
	if len(rs.allow) != 1 || rs.allow[0].String() != "1.2.3.4:*" {
		t.Errorf("allow = %v", rs.allow)
	}
	if len(errs) != 10 {
		t.Errorf("expected 10 complaints, got %d: %v", len(errs), errs)
	}
	if rs.mode != "enforce" {
		t.Errorf("mode = %q", rs.mode)
	}
}

func TestMode(t *testing.T) {
	dir := t.TempDir()
	f := filepath.Join(dir, "network")
	mode := func(content, fallback string) string {
		os.WriteFile(f, []byte(content), 0o644)
		rs, _ := loadRules("", f, fallback)
		return rs.mode
	}
	for _, c := range []struct{ content, fallback, want string }{
		{"allow example.com\n", "", "enforce"},
		{"allow example.com\n", "log", "log"},
		{"mode ask\n", "log", "ask"},
		{"mode log\nmode enforce\n", "log", "enforce"},
		{"mode open\n", "log", "enforce"},
		{"mode log\nmode nonsense\n", "log", "enforce"},
		{"mode off\n", "enforce", "log"},
		{"", "nonsense", "enforce"},
	} {
		if got := mode(c.content, c.fallback); got != c.want {
			t.Errorf("%q with fallback %q: %s, want %s", c.content, c.fallback, got, c.want)
		}
	}
	if rs, _ := loadRules("", filepath.Join(dir, "nothing"), ""); rs.mode != "enforce" {
		t.Errorf("mode without a file = %q", rs.mode)
	}
}

func TestCleanHost(t *testing.T) {
	good := map[string]string{"GitHub.com.": "github.com", "[::1]": "::1", "1.2.3.4": "1.2.3.4", "::ffff:1.2.3.4": "1.2.3.4", "a-b.c_d.e": "a-b.c_d.e"}
	for in, want := range good {
		if got, ok := cleanHost(in); !ok || got != want {
			t.Errorf("cleanHost(%q) = %q %v", in, got, ok)
		}
	}
	for _, in := range []string{"", "a b", "a\tb", "a\nb", "a..b", "-a", "a/b", "a@b", "fe80::1%en0", "ex\x1bample.com", strings.Repeat("a", 254)} {
		if _, ok := cleanHost(in); ok {
			t.Errorf("cleanHost(%q) accepted", in)
		}
	}
}

// ---- end to end ---------------------------------------------------------------

type rig struct {
	t      *testing.T
	p      *proxy
	srv    *httptest.Server
	rules  string
	log    string
	stored []string
}

func newRig(t *testing.T, rules string) *rig {
	t.Helper()
	dir := t.TempDir()
	r := &rig{t: t, rules: filepath.Join(dir, "network"), log: filepath.Join(dir, "net.log")}
	os.WriteFile(r.rules, []byte(rules), 0o644)
	cfg := config{client: "acme", rulesFile: r.rules, logFile: r.log, askTimeout: 600 * time.Millisecond, allowLocal: true}
	cfg.persistHook = func(rule string) error { r.stored = append(r.stored, rule); return nil }
	r.p = newProxy(cfg, "s3cret")
	r.srv = httptest.NewServer(r.p)
	t.Cleanup(r.srv.Close)
	return r
}

func (r *rig) client(token string) *http.Client {
	u, _ := url.Parse(r.srv.URL)
	if token != "" {
		u.User = url.UserPassword("airlock", token)
	}
	return &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(u)}, Timeout: 5 * time.Second}
}

// connect sends a CONNECT by hand and returns the status code and the open connection.
func (r *rig) connect(target, token string) (int, net.Conn, *bufio.Reader) {
	r.t.Helper()
	c, err := net.Dial("tcp", strings.TrimPrefix(r.srv.URL, "http://"))
	if err != nil {
		r.t.Fatal(err)
	}
	req := "CONNECT " + target + " HTTP/1.1\r\nHost: " + target + "\r\n"
	if token != "" {
		req += "Proxy-Authorization: Basic " + base64.StdEncoding.EncodeToString([]byte("airlock:"+token)) + "\r\n"
	}
	io.WriteString(c, req+"\r\n")
	br := bufio.NewReader(c)
	resp, err := http.ReadResponse(br, &http.Request{Method: "CONNECT"})
	if err != nil {
		r.t.Fatal(err)
	}
	return resp.StatusCode, c, br
}

func (r *rig) logged() string {
	b, _ := os.ReadFile(r.log)
	return string(b)
}

func upstream(t *testing.T) (*httptest.Server, string) {
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		if q.Header.Get("Proxy-Authorization") != "" {
			t.Error("the session token reached the upstream server")
		}
		fmt.Fprint(w, "hello from upstream")
	}))
	t.Cleanup(s.Close)
	return s, strings.TrimPrefix(s.URL, "http://")
}

func TestTokenRequired(t *testing.T) {
	_, addr := upstream(t)
	r := newRig(t, "mode log\n")
	for _, tok := range []string{"", "wrong"} {
		resp, err := r.client(tok).Get("http://" + addr + "/")
		if err != nil {
			t.Fatal(err)
		}
		if resp.StatusCode != http.StatusProxyAuthRequired {
			t.Errorf("token %q: status %d", tok, resp.StatusCode)
		}
		if code, c, _ := r.connect(addr, tok); code != http.StatusProxyAuthRequired {
			t.Errorf("CONNECT with token %q: status %d", tok, code)
		} else {
			c.Close()
		}
	}
	if r.logged() != "" {
		t.Errorf("requests without the token must not reach the log: %q", r.logged())
	}
}

func TestEnforce(t *testing.T) {
	_, addr := upstream(t)
	host, port, _ := net.SplitHostPort(addr)
	r := newRig(t, "mode enforce\nallow "+host+":"+port+"\n")

	resp, err := r.client("s3cret").Get("http://" + addr + "/")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != 200 || string(body) != "hello from upstream" {
		t.Errorf("allowed host: %d %q", resp.StatusCode, body)
	}

	// same server, a name that is not on the list
	resp, err = r.client("s3cret").Get("http://localhost:" + port + "/")
	if err != nil {
		t.Fatal(err)
	}
	body, _ = io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusForbidden || !strings.Contains(string(body), "airlock net acme allow localhost:"+port) {
		t.Errorf("unknown host: %d %q", resp.StatusCode, body)
	}

	code, c, br := r.connect(addr, "s3cret")
	if code != 200 {
		t.Fatalf("CONNECT to an allowed host: %d", code)
	}
	io.WriteString(c, "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	raw, _ := io.ReadAll(br)
	c.Close()
	if !strings.Contains(string(raw), "hello from upstream") {
		t.Errorf("tunnel did not carry the answer: %q", raw)
	}
	if code, c, _ := r.connect("localhost:"+port, "s3cret"); code != http.StatusForbidden {
		t.Errorf("CONNECT to an unknown host: %d", code)
	} else {
		c.Close()
	}

	log := r.logged()
	for _, want := range []string{"\tallow\t" + addr + "\t", "\tdeny\tlocalhost:" + port + "\tnot on the list"} {
		if !strings.Contains(log, want) {
			t.Errorf("log lacks %q:\n%s", want, log)
		}
	}
}

func TestLogModeAllowsAndRecords(t *testing.T) {
	_, addr := upstream(t)
	r := newRig(t, "mode log\ndeny localhost:*\n")
	resp, err := r.client("s3cret").Get("http://" + addr + "/")
	if err != nil || resp.StatusCode != 200 {
		t.Fatalf("unknown host in log mode: %v %v", resp, err)
	}
	_, port, _ := net.SplitHostPort(addr)
	resp, _ = r.client("s3cret").Get("http://localhost:" + port + "/")
	if resp.StatusCode != http.StatusForbidden {
		t.Errorf("a deny line must hold in log mode too: %d", resp.StatusCode)
	}
	if !strings.Contains(r.logged(), "\tlog\t"+addr+"\t") {
		t.Errorf("log: %s", r.logged())
	}
}

func TestRulesReloadWithoutRestart(t *testing.T) {
	_, addr := upstream(t)
	r := newRig(t, "mode enforce\n")
	if resp, _ := r.client("s3cret").Get("http://" + addr + "/"); resp.StatusCode != http.StatusForbidden {
		t.Fatalf("before: %d", resp.StatusCode)
	}
	os.WriteFile(r.rules, []byte("mode enforce\nallow "+addr+"\n# changed\n"), 0o644)
	if resp, _ := r.client("s3cret").Get("http://" + addr + "/"); resp.StatusCode != 200 {
		t.Errorf("after: %d", resp.StatusCode)
	}
}

func TestBadTargets(t *testing.T) {
	r := newRig(t, "mode log\n")
	for _, target := range []string{"exa mple.com:443", "example.com:0", "example.com:99999", "ex%00ample.com:443", "a..b:443", "example.com"} {
		c, err := net.Dial("tcp", strings.TrimPrefix(r.srv.URL, "http://"))
		if err != nil {
			t.Fatal(err)
		}
		io.WriteString(c, "CONNECT "+target+" HTTP/1.1\r\nHost: "+target+"\r\nProxy-Authorization: Basic "+
			base64.StdEncoding.EncodeToString([]byte("airlock:s3cret"))+"\r\n\r\n")
		resp, err := http.ReadResponse(bufio.NewReader(c), &http.Request{Method: "CONNECT"})
		if err == nil && resp.StatusCode == 200 {
			t.Errorf("CONNECT %q was accepted", target)
		}
		c.Close()
	}
	if strings.ContainsAny(r.logged(), " %") {
		t.Errorf("unreadable targets reached the log: %q", r.logged())
	}
}

func TestAsk(t *testing.T) {
	_, addr := upstream(t)
	r := newRig(t, "mode ask\n")
	get := func() chan int {
		ch := make(chan int, 1)
		go func() {
			resp, err := r.client("s3cret").Get("http://" + addr + "/")
			if err != nil {
				ch <- -1
				return
			}
			ch <- resp.StatusCode
		}()
		return ch
	}
	waitPending := func() *pending {
		for i := 0; i < 100; i++ {
			r.p.mu.Lock()
			for _, q := range r.p.queue {
				r.p.mu.Unlock()
				return q
			}
			r.p.mu.Unlock()
			time.Sleep(5 * time.Millisecond)
		}
		t.Fatal("no question appeared")
		return nil
	}

	// nobody answers: denied after the timeout, and asked again next time
	if code := <-get(); code != http.StatusForbidden {
		t.Errorf("unanswered: %d", code)
	}

	// two connections to the same target share one question
	a, b := get(), get()
	q := waitPending()
	time.Sleep(50 * time.Millisecond)
	if n := len(r.p.queue); n != 1 {
		t.Errorf("%d questions for one target", n)
	}
	if err := r.p.decide(q.id, "once"); err != nil {
		t.Fatal(err)
	}
	if ca, cb := <-a, <-b; ca != 200 || cb != 200 {
		t.Errorf("after 'once': %d %d", ca, cb)
	}
	// decided for the session: no new question
	if code := <-get(); code != 200 {
		t.Errorf("second request in the session: %d", code)
	}
	if len(r.stored) != 0 {
		t.Errorf("'once' must not be stored: %v", r.stored)
	}
	if err := r.p.decide(q.id, "once"); err == nil {
		t.Error("answering a closed question must fail")
	}

	// a change of the list drops session decisions
	os.WriteFile(r.rules, []byte("mode ask\n# new\n"), 0o644)
	c := get()
	q = waitPending()
	r.p.decide(q.id, "deny")
	if code := <-c; code != http.StatusForbidden {
		t.Errorf("after 'deny': %d", code)
	}
	if code := <-get(); code != http.StatusForbidden {
		t.Errorf("deny must hold for the session: %d", code)
	}

	os.WriteFile(r.rules, []byte("mode ask\n# newer\n"), 0o644)
	c = get()
	q = waitPending()
	// 'always' is stored before the connection goes on: a session that ends
	// right after it takes its proxy along, and the rule must not be lost
	released := false
	r.p.cfg.persistHook = func(rule string) error {
		select {
		case <-q.done:
			released = true
		default:
		}
		r.stored = append(r.stored, rule)
		return nil
	}
	if err := r.p.decide(q.id, "always"); err != nil {
		t.Fatal(err)
	}
	if code := <-c; code != 200 {
		t.Errorf("after 'always': %d", code)
	}
	if len(r.stored) != 1 || r.stored[0] != addr {
		t.Errorf("stored = %v, want [%s]", r.stored, addr)
	}
	if released {
		t.Error("'always' let the connection go on before the rule was stored")
	}
	for _, want := range []string{"\task-deny\t" + addr + "\tno answer in time", "\task-allow\t", "\task-deny\t" + addr + "\tyou decided: deny"} {
		if !strings.Contains(r.logged(), want) {
			t.Errorf("log lacks %q:\n%s", want, r.logged())
		}
	}
}

func TestLocalAddressesAreRefused(t *testing.T) {
	_, addr := upstream(t)
	r := newRig(t, "mode log\n")
	r.p.cfg.allowLocal = false
	resp, err := r.client("s3cret").Get("http://" + addr + "/")
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusForbidden {
		t.Errorf("plain HTTP to this Mac: %d", resp.StatusCode)
	}
	_, port, _ := net.SplitHostPort(addr)
	for _, target := range []string{addr, "localhost:" + port, "[::1]:" + port, "0.0.0.0:" + port, "[::ffff:127.0.0.1]:" + port} {
		if code, c, _ := r.connect(target, "s3cret"); code == 200 {
			t.Errorf("CONNECT %s reached this Mac", target)
		} else {
			c.Close()
		}
	}
	if !strings.Contains(r.logged(), "\tlocal\t"+addr+"\t") {
		t.Errorf("log: %s", r.logged())
	}
	p := &proxy{rules: &ruleSet{ports: []int{3000}}}
	mine := ""
	if list, err := net.InterfaceAddrs(); err == nil {
		for _, x := range list {
			if n, ok := x.(*net.IPNet); ok && n.IP.To4() != nil && !n.IP.IsLoopback() && !n.IP.IsLinkLocalUnicast() {
				mine = n.IP.String()
			}
		}
	}
	refused := []string{"127.0.0.1:80", "127.8.8.8:80", "[::1]:80", "[::ffff:127.0.0.1]:80", "0.0.0.0:80", "0.0.0.0:3000",
		"169.254.169.254:80", "169.254.169.254:3000", "[fe80::1]:80", "224.0.0.1:80"}
	allowed := []string{"93.184.216.34:443", "10.255.254.253:22", "[2606:4700::1111]:443", "127.0.0.1:3000", "[::1]:3000"}
	if mine != "" {
		refused = append(refused, mine+":80")
		allowed = append(allowed, mine+":3000")
	}
	for _, a := range refused {
		if p.guardDial("tcp", a, nil) == nil {
			t.Errorf("guardDial let %s through", a)
		}
	}
	for _, a := range allowed {
		if err := p.guardDial("tcp", a, nil); err != nil {
			t.Errorf("guardDial refused %s: %v", a, err)
		}
	}

	// with the port listed, this Mac is reachable through the proxy
	os.WriteFile(r.rules, []byte("mode log\nport "+port+"\n"), 0o644)
	if resp, _ := r.client("s3cret").Get("http://" + addr + "/"); resp.StatusCode != 200 {
		t.Errorf("listed local port: %d", resp.StatusCode)
	}
}

func TestLogFileIsNotFollowedThroughALink(t *testing.T) {
	r := newRig(t, "mode log\n")
	elsewhere := filepath.Join(t.TempDir(), "victim")
	os.WriteFile(elsewhere, []byte("keep\n"), 0o644)
	os.Remove(r.log)
	if err := os.Symlink(elsewhere, r.log); err != nil {
		t.Fatal(err)
	}
	r.p.record("log", "example.com", "443", "x")
	if b, _ := os.ReadFile(elsewhere); string(b) != "keep\n" {
		t.Errorf("the proxy wrote through a link: %q", b)
	}
}

func TestLogRotation(t *testing.T) {
	old := logMax
	logMax = 200
	defer func() { logMax = old }()
	r := newRig(t, "mode log\n")
	for i := 0; i < 40; i++ {
		r.p.record("log", fmt.Sprintf("host%02d.example", i), "443", "test")
	}
	cur, err := os.ReadFile(r.log)
	if err != nil {
		t.Fatal(err)
	}
	prev, err := os.ReadFile(r.log + ".1")
	if err != nil {
		t.Fatalf("no rotated file: %v", err)
	}
	// each file stays near the limit: the limit plus at most one line
	if len(cur) > 300 || len(prev) > 300 {
		t.Fatalf("files larger than the limit allows: %d and %d bytes", len(cur), len(prev))
	}
	if !strings.Contains(string(cur), "host39.example") {
		t.Fatalf("the newest line is not in the current file: %q", cur)
	}
	if strings.Contains(string(cur)+string(prev), "host00.example") {
		t.Fatal("the oldest line is still kept: nothing was dropped")
	}
	// the two files together are the unbroken end of the log
	all := string(prev) + string(cur)
	lines := strings.Split(strings.TrimSpace(all), "\n")
	for i, l := range lines {
		want := fmt.Sprintf("host%02d.example", 40-len(lines)+i)
		if !strings.Contains(l, want) {
			t.Fatalf("line %d is %q, want %s: lines lost or out of order", i, l, want)
		}
	}
	if entries, _ := os.ReadDir(filepath.Dir(r.log)); len(entries) > 0 {
		for _, e := range entries {
			if strings.HasPrefix(e.Name(), filepath.Base(r.log)) && e.Name() != filepath.Base(r.log) && e.Name() != filepath.Base(r.log)+".1" {
				t.Fatalf("unexpected file %s", e.Name())
			}
		}
	}
}

func TestControlSocket(t *testing.T) {
	_, addr := upstream(t)
	r := newRig(t, "mode ask\n")
	r.p.cfg.askTimeout = 5 * time.Second
	dir, err := os.MkdirTemp("/tmp", "alp")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	sock := filepath.Join(dir, "s")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	stop := make(chan string, 1)
	go r.p.serveCtl(ln, "k3y", 1234, stop)
	ctl := func(cmd string) string {
		c, err := net.Dial("unix", sock)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		fmt.Fprintln(c, cmd)
		b, _ := io.ReadAll(c)
		return string(b)
	}
	for _, try := range []string{"status", "wrong status", "decide 1 once", " ", "k3y"} {
		if s := ctl(try); !strings.HasPrefix(s, "error: not allowed") {
			t.Errorf("control command %q without the key: %q", try, s)
		}
	}
	plain := ctl
	ctl = func(cmd string) string { return plain("k3y " + cmd) }
	if s := ctl("status"); !strings.Contains(s, "mode=ask") || !strings.Contains(s, "port=1234") {
		t.Errorf("status: %q", s)
	}
	done := make(chan int, 1)
	go func() {
		resp, err := r.client("s3cret").Get("http://" + addr + "/")
		if err != nil {
			done <- -1
			return
		}
		done <- resp.StatusCode
	}()
	var line string
	for i := 0; i < 200 && line == ""; i++ {
		time.Sleep(5 * time.Millisecond)
		line = ctl("pending")
	}
	f := strings.Split(strings.TrimSpace(line), "\t")
	if len(f) != 3 || f[1] != addr {
		t.Fatalf("pending: %q", line)
	}
	if s := ctl("decide " + f[0] + " maybe"); !strings.HasPrefix(s, "error:") {
		t.Errorf("bad answer accepted: %q", s)
	}
	if s := ctl("decide " + f[0] + " once"); strings.TrimSpace(s) != "ok" {
		t.Errorf("decide: %q", s)
	}
	if code := <-done; code != 200 {
		t.Errorf("request after decide: %d", code)
	}
	if s := ctl("recent"); !strings.Contains(s, "ask-allow\t"+addr) {
		t.Errorf("recent: %q", s)
	}
	ctl("stop")
	select {
	case <-stop:
	case <-time.After(time.Second):
		t.Error("stop did not arrive")
	}
}
