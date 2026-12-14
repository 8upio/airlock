// airlock-proxy: the only way out of an airlock workspace (finding F6).
//
// airlock starts one instance per workspace session, outside the sandbox, on
// a random port of 127.0.0.1. The Seatbelt profile of the session allows
// outbound connections to that port only. The proxy speaks CONNECT and plain
// HTTP, does not open TLS, and decides by host name and port.
//
//	airlock-proxy serve  --client NAME --rules FILE [--defaults FILE] [--mode M] [--log FILE]
//	                     [--socket PATH] [--parent PID] [--airlock PATH]
//	airlock-proxy ctl    SOCKET status | pending | recent | decide ID once|always|deny | stop
//	airlock-proxy connect HOST PORT     stdin/stdout through the proxy (ssh ProxyCommand)
//	airlock-proxy check  [--defaults FILE] --rules FILE HOST PORT
//	airlock-proxy relay  --rules FILE --dir DIR [--pidfile FILE]   listed Unix sockets for running sessions (relay.go)
//	airlock-proxy version
package main

import (
	"bufio"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const version = "1"

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: airlock-proxy serve | ctl | connect | check | relay | version")
		os.Exit(2)
	}
	var err error
	switch os.Args[1] {
	case "serve":
		err = cmdServe(os.Args[2:])
	case "ctl":
		err = cmdCtl(os.Args[2:])
	case "connect":
		err = cmdConnect(os.Args[2:])
	case "check":
		err = cmdCheck(os.Args[2:])
	case "relay":
		err = cmdRelay(os.Args[2:])
	case "version":
		fmt.Println("airlock-proxy", version)
	default:
		err = fmt.Errorf("unknown command %q", os.Args[1])
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "airlock-proxy:", err)
		os.Exit(1)
	}
}

func cmdCheck(args []string) error {
	fs := flag.NewFlagSet("check", flag.ContinueOnError)
	rules := fs.String("rules", "", "the client's network file")
	defaults := fs.String("defaults", "", "defaults for all clients")
	mode := fs.String("mode", "", "mode when the file names none")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if fs.NArg() != 2 {
		return fmt.Errorf("usage: airlock-proxy check [--defaults FILE] --rules FILE HOST PORT")
	}
	host, ok1 := cleanHost(fs.Arg(0))
	port, ok2 := cleanPort(fs.Arg(1))
	if !ok1 || !ok2 {
		return fmt.Errorf("unreadable host or port")
	}
	rs, errs := loadRules(*defaults, *rules, *mode)
	for _, e := range errs {
		fmt.Fprintln(os.Stderr, "airlock-proxy:", e)
	}
	v, why := rs.decide(host, port)
	fmt.Printf("%s\t%s\t%s\n", v, rs.mode, why)
	return nil
}

func cmdServe(args []string) error {
	fs := flag.NewFlagSet("serve", flag.ContinueOnError)
	var cfg config
	fs.StringVar(&cfg.client, "client", "", "client name")
	fs.StringVar(&cfg.rulesFile, "rules", "", "the client's network file")
	fs.StringVar(&cfg.defaults, "defaults", "", "defaults for all clients")
	fs.StringVar(&cfg.mode, "mode", "", "mode when the client's file names none")
	fs.StringVar(&cfg.logFile, "log", "", "log file (opened and closed per line)")
	fs.StringVar(&cfg.airlock, "airlock", "", "airlock CLI, to store 'always' decisions")
	fs.DurationVar(&cfg.askTimeout, "ask-timeout", 30*time.Second, "how long a question stays open")
	fs.BoolVar(&cfg.dialog, "dialog", true, "show a macOS dialog when nobody watches")
	socket := fs.String("socket", "", "control socket")
	parent := fs.Int("parent", 0, "exit when this process is gone")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if cfg.client == "" || cfg.rulesFile == "" {
		return fmt.Errorf("serve needs --client and --rules")
	}
	os.Chdir("/") // never keep a directory of the client volume busy

	raw := make([]byte, 16)
	if _, err := rand.Read(raw); err != nil {
		return err
	}
	token := hex.EncodeToString(raw)
	p := newProxy(cfg, token)

	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	port := ln.Addr().(*net.TCPAddr).Port

	stop := make(chan string, 4)
	if *socket != "" {
		os.Remove(*socket)
		old := syscall.Umask(0o077)
		cl, err := net.Listen("unix", *socket)
		syscall.Umask(old)
		if err != nil {
			return err
		}
		defer os.Remove(*socket)
		// Second lock on the control socket, next to the sandbox rule that keeps
		// workspaces away from sockets in the home: every request must carry
		// this key, which lies in a file no sandbox can read.
		kraw := make([]byte, 16)
		if _, err := rand.Read(kraw); err != nil {
			return err
		}
		key := hex.EncodeToString(kraw)
		os.Remove(*socket + ".key")
		kf, err := os.OpenFile(*socket+".key", os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o600)
		if err != nil {
			return err
		}
		fmt.Fprintln(kf, key)
		kf.Close()
		defer os.Remove(*socket + ".key")
		go p.serveCtl(cl, key, port, stop)
	}
	if *parent > 0 {
		go func() {
			for {
				time.Sleep(time.Second)
				if err := syscall.Kill(*parent, 0); err == syscall.ESRCH {
					stop <- "session ended"
					return
				}
			}
		}()
	}
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	go func() { <-sig; stop <- "signal" }()

	srv := &http.Server{Handler: p, ReadHeaderTimeout: 30 * time.Second}
	go func() {
		if err := srv.Serve(ln); err != nil && err != http.ErrServerClosed {
			stop <- err.Error()
		}
	}()

	// The one line airlock waits for. The token never appears in an argument list.
	fmt.Printf("ready %d %s\n", port, token)
	os.Stdout.Close()

	<-stop
	srv.Close()
	return nil
}

// ---- control socket ----------------------------------------------------------
//
// One request line (key, command), a text answer, then the connection is
// closed. The socket lives in airlock's state directory, out of reach of every
// sandbox; the key next to it is the second lock.

func (p *proxy) serveCtl(ln net.Listener, key string, port int, stop chan<- string) {
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		go func() {
			defer c.Close()
			c.SetDeadline(time.Now().Add(30 * time.Second))
			line, _ := bufio.NewReader(c).ReadString('\n')
			f := strings.Fields(line)
			if len(f) < 2 || subtle.ConstantTimeCompare([]byte(f[0]), []byte(key)) != 1 {
				fmt.Fprintln(c, "error: not allowed")
				return
			}
			f = f[1:]
			switch f[0] {
			case "status":
				p.reload()
				p.mu.Lock()
				fmt.Fprintf(c, "client=%s\nmode=%s\nport=%d\npending=%d\n", p.cfg.client, p.rules.mode, port, len(p.queue))
				p.mu.Unlock()
			case "pending":
				p.mu.Lock()
				p.lastWatch = time.Now()
				qs := make([]*pending, 0, len(p.queue))
				for _, q := range p.queue {
					qs = append(qs, q)
				}
				p.mu.Unlock()
				sort.Slice(qs, func(i, j int) bool { return qs[i].id < qs[j].id })
				for _, q := range qs {
					left := int((p.cfg.askTimeout - time.Since(q.created)).Seconds())
					fmt.Fprintf(c, "%d\t%s\t%d\n", q.id, net.JoinHostPort(q.host, q.port), left)
				}
			case "recent":
				p.mu.Lock()
				evs := append([]event(nil), p.recent...)
				p.mu.Unlock()
				for _, e := range evs {
					fmt.Fprintf(c, "%s\t%s\t%s\t%s\n", e.at.Local().Format("15:04:05"), e.verdict, e.target, e.reason)
				}
			case "decide":
				if len(f) != 3 {
					fmt.Fprintln(c, "error: decide ID once|always|deny")
					return
				}
				id, _ := strconv.Atoi(f[1])
				c.SetDeadline(time.Now().Add(40 * time.Second))
				if err := p.decide(id, f[2]); err != nil {
					fmt.Fprintln(c, "error:", err)
					return
				}
				fmt.Fprintln(c, "ok")
			case "stop":
				fmt.Fprintln(c, "ok")
				stop <- "stopped"
			default:
				fmt.Fprintln(c, "error: unknown command")
			}
		}()
	}
}

func cmdCtl(args []string) error {
	if len(args) < 2 {
		return fmt.Errorf("usage: airlock-proxy ctl SOCKET COMMAND...")
	}
	c, err := net.DialTimeout("unix", args[0], 2*time.Second)
	if err != nil {
		return err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(45 * time.Second))
	key, err := os.ReadFile(args[0] + ".key")
	if err != nil {
		return err
	}
	fmt.Fprintln(c, strings.TrimSpace(string(key))+" "+strings.Join(args[1:], " "))
	out, _ := io.ReadAll(c)
	os.Stdout.Write(out)
	if strings.HasPrefix(string(out), "error:") {
		os.Exit(1)
	}
	return nil
}

// ---- connect: a pipe through the proxy, for ssh inside the workspace ---------

func cmdConnect(args []string) error {
	if len(args) != 2 {
		return fmt.Errorf("usage: airlock-proxy connect HOST PORT")
	}
	env := os.Getenv("AIRLOCK_PROXY")
	if env == "" {
		env = os.Getenv("HTTPS_PROXY")
	}
	u, err := url.Parse(env)
	if err != nil || u.Host == "" {
		return fmt.Errorf("no proxy in AIRLOCK_PROXY")
	}
	c, err := net.DialTimeout("tcp", u.Host, 5*time.Second)
	if err != nil {
		return err
	}
	defer c.Close()
	target := net.JoinHostPort(args[0], args[1])
	req := "CONNECT " + target + " HTTP/1.1\r\nHost: " + target + "\r\n"
	if u.User != nil {
		pw, _ := u.User.Password()
		req += "Proxy-Authorization: Basic " + base64.StdEncoding.EncodeToString([]byte(u.User.Username()+":"+pw)) + "\r\n"
	}
	if _, err := io.WriteString(c, req+"\r\n"); err != nil {
		return err
	}
	br := bufio.NewReader(c)
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodConnect})
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 2048))
		return fmt.Errorf("%s", strings.TrimSpace(string(body)))
	}
	go func() {
		io.Copy(c, os.Stdin)
		if tc, ok := c.(*net.TCPConn); ok {
			tc.CloseWrite()
		}
	}()
	// Finished when the far side is: what it still sends after our input
	// ended must arrive.
	io.Copy(os.Stdout, br)
	return nil
}
