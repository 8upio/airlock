package main

import (
	"bufio"
	"context"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

type config struct {
	client      string
	rulesFile   string
	defaults    string
	mode        string // used when the client's file has no mode line
	logFile     string
	airlock     string        // path of the airlock CLI, to store "always" decisions
	askTimeout  time.Duration // a held connection counts as denied after this
	dialog      bool          // show a macOS dialog when nobody watches
	allowLocal  bool          // tests only: let the proxy connect to loopback
	persistHook func(rule string) error
}

type event struct {
	at      time.Time
	verdict string
	target  string
	reason  string
}

type pending struct {
	id      int
	host    string
	port    string
	created time.Time
	done    chan struct{}
	answer  string // allow | deny, set before done is closed
}

type proxy struct {
	cfg   config
	token string

	mu        sync.Mutex
	rules     *ruleSet
	rulesSig  string
	session   map[string]string // target -> allow | deny, decided in ask mode for this session
	queue     map[string]*pending
	nextID    int
	recent    []event
	lastWatch time.Time
	dialogOn  bool

	dialer    *net.Dialer
	transport *http.Transport
}

// logMax is the size at which the log file is moved to <name>.1, replacing
// the one before. A variable so that the test can lower it.
var logMax int64 = 4 << 20

func newProxy(cfg config, token string) *proxy {
	p := &proxy{cfg: cfg, token: token, session: map[string]string{}, queue: map[string]*pending{}}
	p.dialer = &net.Dialer{Timeout: 15 * time.Second, Control: p.guardDial}
	p.transport = &http.Transport{
		Proxy:                 nil,
		DialContext:           p.dialer.DialContext,
		ResponseHeaderTimeout: 60 * time.Second,
		IdleConnTimeout:       30 * time.Second,
		MaxIdleConns:          16,
	}
	p.reload()
	return p
}

// guardDial looks at the address a connection really goes to, after name
// resolution. The proxy runs outside the sandbox: without this a workspace
// could reach every service on this Mac through it (a database of another
// client on localhost, or one that listens on all interfaces).
func (p *proxy) guardDial(network, address string, _ syscall.RawConn) error {
	if p.cfg.allowLocal {
		return nil
	}
	ap, err := netip.ParseAddrPort(address)
	if err != nil {
		return fmt.Errorf("airlock: unreadable address %q", address)
	}
	if p.localRefused(ap.Addr(), int(ap.Port())) {
		return errLocal
	}
	return nil
}

// localRefused: link-local, multicast and unspecified addresses never; this
// Mac's own addresses (loopback and its interfaces) only on a port the client
// lists with `port`, the same ports the sandbox lets it reach directly.
func (p *proxy) localRefused(a netip.Addr, port int) bool {
	a = a.Unmap()
	if a.IsUnspecified() || a.IsLinkLocalUnicast() || a.IsMulticast() {
		return true
	}
	if !a.IsLoopback() && !ownAddr(a) {
		return false
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.rules != nil {
		for _, ok := range p.rules.ports {
			if ok == port {
				return false
			}
		}
	}
	return true
}

var own struct {
	sync.Mutex
	at    time.Time
	addrs map[netip.Addr]bool
}

// ownAddr reports whether a is an address of one of this Mac's interfaces.
func ownAddr(a netip.Addr) bool {
	own.Lock()
	defer own.Unlock()
	if own.addrs == nil || time.Since(own.at) > 3*time.Second {
		m := map[netip.Addr]bool{}
		if list, err := net.InterfaceAddrs(); err == nil {
			for _, x := range list {
				if n, ok := x.(*net.IPNet); ok {
					if ip, ok := netip.AddrFromSlice(n.IP); ok {
						m[ip.Unmap()] = true
					}
				}
			}
		}
		own.addrs, own.at = m, time.Now()
	}
	return own.addrs[a]
}

// refuseLocal answers a target that is written as a local address right away,
// before the list is asked.
func (p *proxy) refuseLocal(w http.ResponseWriter, host, port string) bool {
	a, err := netip.ParseAddr(host)
	if p.cfg.allowLocal || err != nil {
		return false
	}
	p.reload()
	n, _ := strconv.Atoi(port)
	if !p.localRefused(a, n) {
		return false
	}
	p.dialFailed(w, host, port, errLocal)
	return true
}

var errLocal = errors.New("airlock: addresses of this Mac are reachable only on a port listed with `airlock net <client> port <n>`, link-local addresses never")

func fileSig(name string) string {
	if name == "" {
		return ""
	}
	st, err := os.Stat(name)
	if err != nil {
		return "-"
	}
	return fmt.Sprintf("%d/%d", st.ModTime().UnixNano(), st.Size())
}

// reload reads the rules again when a file changed. Decisions made for this
// session are dropped then: the list is the newer word.
func (p *proxy) reload() {
	sig := fileSig(p.cfg.defaults) + " " + fileSig(p.cfg.rulesFile)
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.rules != nil && sig == p.rulesSig {
		return
	}
	rs, errs := loadRules(p.cfg.defaults, p.cfg.rulesFile, p.cfg.mode)
	for _, e := range errs {
		fmt.Fprintln(os.Stderr, "airlock-proxy:", e)
	}
	p.rules, p.rulesSig = rs, sig
	p.session = map[string]string{}
}

func (p *proxy) record(verdict, host, port, reason string) {
	ev := event{time.Now(), verdict, net.JoinHostPort(host, port), reason}
	p.mu.Lock()
	p.recent = append(p.recent, ev)
	if len(p.recent) > 200 {
		p.recent = p.recent[len(p.recent)-200:]
	}
	p.mu.Unlock()
	if p.cfg.logFile == "" {
		return
	}
	// Opened and closed for every line: a file held open on the client volume
	// would block unmounting it.
	// Rotation: one older file is kept, so the log never takes more than about
	// twice logMax of the client volume.
	if st, err := os.Lstat(p.cfg.logFile); err == nil && st.Size() > logMax {
		os.Rename(p.cfg.logFile, p.cfg.logFile+".1")
	}
	f, err := os.OpenFile(p.cfg.logFile, os.O_APPEND|os.O_CREATE|os.O_WRONLY|syscall.O_NOFOLLOW, 0o644)
	if err != nil {
		return
	}
	fmt.Fprintf(f, "%s\t%s\t%s\t%s\n", ev.at.UTC().Format(time.RFC3339), verdict, ev.target, reason)
	f.Close()
}

// permit decides one connection. It may block in ask mode.
func (p *proxy) permit(ctx context.Context, host, port string) bool {
	p.reload()
	target := net.JoinHostPort(host, port)
	p.mu.Lock()
	verdict, why := p.rules.decide(host, port)
	mode := p.rules.mode
	if verdict == "unknown" {
		if s, ok := p.session[target]; ok {
			verdict, why = s, "decided for this session"
		}
	}
	p.mu.Unlock()

	switch verdict {
	case "allow":
		p.record("allow", host, port, why)
		return true
	case "deny":
		p.record("deny", host, port, why)
		return false
	}
	switch mode {
	case "log":
		p.record("log", host, port, "not on the list, mode log")
		return true
	case "ask":
		ok, how := p.ask(ctx, host, port)
		if ok {
			p.record("ask-allow", host, port, how)
		} else {
			p.record("ask-deny", host, port, how)
		}
		return ok
	}
	p.record("deny", host, port, "not on the list")
	return false
}

// ask holds a connection until someone outside the sandbox decides.
// Connections to the same target share one question.
func (p *proxy) ask(ctx context.Context, host, port string) (bool, string) {
	target := net.JoinHostPort(host, port)
	p.mu.Lock()
	q := p.queue[target]
	if q == nil {
		p.nextID++
		q = &pending{id: p.nextID, host: host, port: port, created: time.Now(), done: make(chan struct{})}
		p.queue[target] = q
		go p.expire(q)
		go p.maybeDialog()
	}
	p.mu.Unlock()
	select {
	case <-q.done:
		return q.answer == "allow", q.reasonText()
	case <-ctx.Done():
		return false, "client gave up"
	}
}

func (q *pending) reasonText() string {
	if q.answer == "" {
		return "no answer in time"
	}
	return "you decided: " + q.answer
}

func (p *proxy) expire(q *pending) {
	select {
	case <-q.done:
	case <-time.After(p.cfg.askTimeout):
		p.mu.Lock()
		p.finish(q, "", false)
		p.mu.Unlock()
	}
}

// finish closes one question. Callers hold p.mu.
func (p *proxy) finish(q *pending, answer string, remember bool) {
	target := net.JoinHostPort(q.host, q.port)
	if p.queue[target] != q {
		return
	}
	delete(p.queue, target)
	q.answer = answer
	if remember && answer != "" {
		p.session[target] = answer
	}
	close(q.done)
}

// decide answers a question by id: once (this session), always (stored in the
// client's list) or deny (this session).
func (p *proxy) decide(id int, how string) error {
	p.mu.Lock()
	var q *pending
	for _, x := range p.queue {
		if x.id == id {
			q = x
		}
	}
	if q == nil {
		p.mu.Unlock()
		return fmt.Errorf("no open question %d", id)
	}
	var stored error
	switch how {
	case "once":
		p.finish(q, "allow", true)
	case "always":
		// Store first, then let the connection go on: a session that ends
		// right after it takes this proxy along, and the rule with it.
		p.mu.Unlock()
		stored = p.persist(asRule(q.host, q.port))
		p.mu.Lock()
		p.finish(q, "allow", true) // nothing, if it ran out in the meantime
	case "deny":
		p.finish(q, "deny", true)
	default:
		p.mu.Unlock()
		return fmt.Errorf("unknown answer %q (once | always | deny)", how)
	}
	p.mu.Unlock()
	if stored != nil {
		return fmt.Errorf("allowed for this session, but not stored: %v", stored)
	}
	return nil
}

func (p *proxy) persist(rule string) error {
	if p.cfg.persistHook != nil {
		return p.cfg.persistHook(rule)
	}
	if p.cfg.airlock == "" {
		return errors.New("no airlock command known")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, p.cfg.airlock, "net", p.cfg.client, "allow", rule)
	cmd.Dir = "/"
	out, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("%v: %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

// maybeDialog shows one macOS dialog after another while questions are open
// and no `airlock net <client> watch` is polling.
func (p *proxy) maybeDialog() {
	if !p.cfg.dialog {
		return
	}
	p.mu.Lock()
	if p.dialogOn {
		p.mu.Unlock()
		return
	}
	p.dialogOn = true
	p.mu.Unlock()
	defer func() { p.mu.Lock(); p.dialogOn = false; p.mu.Unlock() }()

	time.Sleep(1500 * time.Millisecond) // give a watch view the chance to answer first
	for {
		p.mu.Lock()
		var q *pending
		for _, x := range p.queue {
			if q == nil || x.id < q.id {
				q = x
			}
		}
		watched := time.Since(p.lastWatch) < 4*time.Second
		p.mu.Unlock()
		if q == nil || watched {
			return
		}
		left := p.cfg.askTimeout - time.Since(q.created)
		if left < 2*time.Second {
			<-q.done
			continue
		}
		switch showDialog(p.cfg.client, net.JoinHostPort(q.host, q.port), left) {
		case "Always":
			p.decide(q.id, "always")
		case "This session":
			p.decide(q.id, "once")
		case "Deny":
			p.decide(q.id, "deny")
		default:
			<-q.done
		}
	}
}

// showDialog passes client and target as arguments, never as script text.
func showDialog(client, target string, wait time.Duration) string {
	ctx, cancel := context.WithTimeout(context.Background(), wait+5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/usr/bin/osascript",
		"-e", "on run argv",
		"-e", `set r to display dialog ("The workspace " & item 1 of argv & " wants to connect to" & return & return & item 2 of argv) with title "airlock" buttons {"Deny", "This session", "Always"} default button "Deny" giving up after (item 3 of argv as integer)`,
		"-e", "if gave up of r then return \"\"",
		"-e", "return button returned of r",
		"-e", "end run",
		client, target, fmt.Sprint(int(wait.Seconds())))
	cmd.Dir = "/"
	out, err := cmd.Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}

// ---- HTTP side -------------------------------------------------------------

func (p *proxy) authorized(r *http.Request) bool {
	h := r.Header.Get("Proxy-Authorization")
	const pre = "Basic "
	if len(h) < len(pre) || !strings.EqualFold(h[:len(pre)], pre) {
		return false
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(h[len(pre):]))
	if err != nil {
		return false
	}
	_, pw, ok := strings.Cut(string(raw), ":")
	return ok && subtle.ConstantTimeCompare([]byte(pw), []byte(p.token)) == 1
}

func (p *proxy) refuse(w http.ResponseWriter, host, port string) {
	w.Header().Set("X-Airlock", "denied")
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.WriteHeader(http.StatusForbidden)
	fmt.Fprintf(w, "airlock: %s is not on the network list of client '%s'.\nOutside the workspace: airlock net %s allow %s\n",
		net.JoinHostPort(host, port), p.cfg.client, p.cfg.client, asRule(host, port))
}

func (p *proxy) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if !p.authorized(r) {
		w.Header().Set("Proxy-Authenticate", `Basic realm="airlock"`)
		http.Error(w, "airlock: this proxy belongs to one workspace session", http.StatusProxyAuthRequired)
		return
	}
	if r.Method == http.MethodConnect {
		p.serveConnect(w, r)
		return
	}
	if !r.URL.IsAbs() || r.URL.Scheme != "http" {
		http.Error(w, "airlock: this is a proxy (CONNECT and plain HTTP only)", http.StatusBadRequest)
		return
	}
	hp := r.URL.Port()
	if hp == "" {
		hp = "80"
	}
	host, ok1 := cleanHost(r.URL.Hostname())
	port, ok2 := cleanPort(hp)
	if !ok1 || !ok2 {
		http.Error(w, "airlock: unreadable host or port", http.StatusBadRequest)
		return
	}
	if p.refuseLocal(w, host, port) {
		return
	}
	if !p.permit(r.Context(), host, port) {
		p.refuse(w, host, port)
		return
	}
	out := r.Clone(r.Context())
	out.RequestURI = ""
	out.URL.Host = net.JoinHostPort(host, port)
	dropHopHeaders(out.Header)
	resp, err := p.transport.RoundTrip(out)
	if err != nil {
		p.dialFailed(w, host, port, err)
		return
	}
	defer resp.Body.Close()
	dropHopHeaders(resp.Header)
	for k, vv := range resp.Header {
		for _, v := range vv {
			w.Header().Add(k, v)
		}
	}
	w.WriteHeader(resp.StatusCode)
	io.Copy(flushWriter{w}, resp.Body)
}

func (p *proxy) dialFailed(w http.ResponseWriter, host, port string, err error) {
	if errors.Is(err, errLocal) {
		p.record("local", host, port, "address of this Mac or link-local, port not listed")
		http.Error(w, errLocal.Error(), http.StatusForbidden)
		return
	}
	http.Error(w, "airlock: could not reach "+net.JoinHostPort(host, port)+": "+err.Error(), http.StatusBadGateway)
}

type flushWriter struct{ w http.ResponseWriter }

func (f flushWriter) Write(b []byte) (int, error) {
	n, err := f.w.Write(b)
	if fl, ok := f.w.(http.Flusher); ok {
		fl.Flush()
	}
	return n, err
}

var hopHeaders = []string{"Connection", "Proxy-Connection", "Keep-Alive", "Proxy-Authenticate",
	"Proxy-Authorization", "Te", "Trailer", "Transfer-Encoding", "Upgrade"}

func dropHopHeaders(h http.Header) {
	for _, f := range h.Values("Connection") {
		for _, name := range strings.Split(f, ",") {
			if name = strings.TrimSpace(name); name != "" {
				h.Del(name)
			}
		}
	}
	for _, k := range hopHeaders {
		h.Del(k)
	}
}

func (p *proxy) serveConnect(w http.ResponseWriter, r *http.Request) {
	h, pt, err := net.SplitHostPort(r.Host)
	if err != nil {
		http.Error(w, "airlock: CONNECT needs host:port", http.StatusBadRequest)
		return
	}
	host, ok1 := cleanHost(h)
	port, ok2 := cleanPort(pt)
	if !ok1 || !ok2 {
		http.Error(w, "airlock: unreadable host or port", http.StatusBadRequest)
		return
	}
	if p.refuseLocal(w, host, port) {
		return
	}
	if !p.permit(r.Context(), host, port) {
		p.refuse(w, host, port)
		return
	}
	up, err := p.dialer.DialContext(r.Context(), "tcp", net.JoinHostPort(host, port))
	if err != nil {
		p.dialFailed(w, host, port, err)
		return
	}
	defer up.Close()
	hj, ok := w.(http.Hijacker)
	if !ok {
		http.Error(w, "airlock: cannot take over the connection", http.StatusInternalServerError)
		return
	}
	down, buf, err := hj.Hijack()
	if err != nil {
		return
	}
	defer down.Close()
	down.SetDeadline(time.Time{})
	io.WriteString(down, "HTTP/1.1 200 Connection established\r\n\r\n")
	relay(up, down, buf.Reader)
}

type halfCloser interface{ CloseWrite() error }

// relay copies both ways until both directions are finished.
func relay(up net.Conn, down net.Conn, fromDown *bufio.Reader) {
	done := make(chan struct{}, 2)
	go func() {
		io.Copy(up, fromDown)
		if c, ok := up.(halfCloser); ok {
			c.CloseWrite()
		}
		done <- struct{}{}
	}()
	go func() {
		io.Copy(down, up)
		if c, ok := down.(halfCloser); ok {
			c.CloseWrite()
		}
		done <- struct{}{}
	}()
	<-done
	// The other direction gets a moment to drain, then both ends are closed.
	select {
	case <-done:
	case <-time.After(10 * time.Second):
	}
}
