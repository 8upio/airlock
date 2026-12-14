package main

// relay: Unix sockets the user lists for a client become reachable in shells
// that are already running.
//
// A Seatbelt profile cannot be changed once a process has started, so a socket
// listed with "airlock net <client> socket <path>" used to reach a workspace
// only at its next start. The relay runs outside the sandbox, one per mounted
// client, and offers every listed socket under <client>/.airlock/run/<name>,
// a place every session of that client may connect to and none may write to.
// It reads the list again every second.
//
// It forwards to exactly the listed paths, and only when no link is involved
// and the path lies where no workspace can write (see relayHome): a session
// that started before the socket was listed has no rule yet that keeps it from
// planting a link under that name. Other sockets work from the next start on.

import (
	"bufio"
	"flag"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// Where a listed socket may lie to be served to running sessions. A workspace
// can write wherever you can outside /Users and /Volumes (the profile allows by
// default), so the rule is positive: under your real home (relayHome), and
// there not under a folder a workspace can write to (relayUnsafe: the client
// volumes, airlock's own state; relayUnsafeDir: tools any client shares read-write). Anywhere
// a session can write it could swap the listed name for a link, or hard-link
// another socket under it, between our check and our connect. Where it cannot
// write, neither the name nor a folder above it can change under us.
// Compared without case: the usual macOS volume does not tell /TMP from /tmp.
var relayHome = ""
var relayUnsafe []string

// relayUnsafeDir holds one file per client (<client>.rw) with the folders of
// your home that this client's sessions can write to: tools it shares
// read-write. airlock writes the file before it starts a session, so it is read
// again for every decision: a client opened later counts as well.
var relayUnsafeDir = ""

func relayUnsafeNow() []string {
	out := append([]string{}, relayUnsafe...)
	if relayUnsafeDir == "" {
		return out
	}
	files, _ := filepath.Glob(filepath.Join(relayUnsafeDir, "*.rw"))
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		for _, l := range strings.Split(string(b), "\n") {
			if strings.HasPrefix(l, "/") {
				out = append(out, l)
			}
		}
	}
	return out
}

type listFlag []string

func (l *listFlag) String() string     { return strings.Join(*l, ",") }
func (l *listFlag) Set(v string) error { *l = append(*l, v); return nil }

func under(path, dir string) bool {
	path, dir = strings.ToLower(path), strings.ToLower(strings.TrimRight(dir, "/"))
	return dir != "" && (path == dir || strings.HasPrefix(path, dir+"/"))
}

var relayPathOK = regexp.MustCompile(`^/[A-Za-z0-9._/@:+-]+$`)

// relayTargets reads the "socket <path>" lines of a client's network file.
func relayTargets(rules string) []string {
	st, err := os.Lstat(rules)
	if err != nil || !st.Mode().IsRegular() {
		return nil
	}
	f, err := os.Open(rules)
	if err != nil {
		return nil
	}
	defer f.Close()
	var out []string
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := sc.Text()
		if i := strings.IndexByte(line, '#'); i >= 0 {
			line = line[:i]
		}
		fl := strings.Fields(line)
		if len(fl) == 2 && fl[0] == "socket" && relayPathOK.MatchString(fl[1]) && !strings.Contains(fl[1], "..") {
			out = append(out, fl[1])
		}
	}
	return out
}

// relayAllowed says whether a listed path may be served to running sessions.
func relayAllowed(target string) error {
	if !filepath.IsAbs(target) || filepath.Clean(target) != target {
		return fmt.Errorf("not a plain absolute path")
	}
	real, err := filepath.EvalSymlinks(target)
	if err != nil {
		return err
	}
	if !strings.EqualFold(real, target) {
		return fmt.Errorf("a link is on the way (real path %s): list the real path", real)
	}
	if relayHome == "" || !under(real, relayHome) || strings.EqualFold(real, relayHome) {
		return fmt.Errorf("outside your home, where a workspace can write: reachable from the next start on")
	}
	for _, d := range relayUnsafeNow() {
		if under(real, d) {
			return fmt.Errorf("in a folder a workspace can or could write to (%s): reachable from the next start on", d)
		}
	}
	st, err := os.Lstat(target)
	if err != nil {
		return err
	}
	if st.Mode()&os.ModeSocket == 0 {
		return fmt.Errorf("not a socket")
	}
	if sys, ok := st.Sys().(*syscall.Stat_t); ok && sys.Nlink > 1 {
		return fmt.Errorf("has a second name (hard link)")
	}
	return nil
}

type sockRelay struct {
	dir string
	mu  sync.Mutex
	ls  map[string]*net.UnixListener // target -> listener
}

func (r *sockRelay) name(target string) string { return filepath.Join(r.dir, filepath.Base(target)) }

// sync brings the listeners in line with the list.
func (r *sockRelay) sync(targets []string) {
	want := map[string]bool{}
	taken := map[string]bool{}
	for _, t := range targets {
		n := r.name(t)
		if taken[n] || relayAllowed(t) != nil {
			continue
		}
		taken[n] = true
		want[t] = true
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	for t, l := range r.ls {
		if !want[t] {
			l.Close()
			os.Remove(r.name(t))
			delete(r.ls, t)
		}
	}
	for t := range want {
		if r.ls[t] != nil {
			continue
		}
		n := r.name(t)
		if st, err := os.Lstat(n); err == nil {
			if st.Mode()&os.ModeSocket == 0 {
				continue // something else has that name: leave it alone
			}
			os.Remove(n) // left behind by a relay that was killed
		}
		l, err := net.ListenUnix("unix", &net.UnixAddr{Name: n, Net: "unix"})
		if err != nil {
			continue
		}
		l.SetUnlinkOnClose(false)
		r.ls[t] = l
		go r.serve(l, t)
	}
}

func (r *sockRelay) serve(l *net.UnixListener, target string) {
	for {
		c, err := l.AcceptUnix()
		if err != nil {
			return
		}
		go func() {
			defer c.Close()
			if relayAllowed(target) != nil { // again: the path may have changed since
				return
			}
			up, err := net.DialUnix("unix", nil, &net.UnixAddr{Name: target, Net: "unix"})
			if err != nil {
				return
			}
			defer up.Close()
			done := make(chan struct{}, 2)
			pipe := func(dst, src *net.UnixConn) {
				io.Copy(dst, src)
				dst.CloseWrite()
				done <- struct{}{}
			}
			go pipe(up, c)
			go pipe(c, up)
			<-done
			<-done
		}()
	}
}

func (r *sockRelay) closeAll() {
	r.mu.Lock()
	defer r.mu.Unlock()
	for t, l := range r.ls {
		l.Close()
		os.Remove(r.name(t))
		delete(r.ls, t)
	}
}

func cmdRelay(args []string) error {
	fs := flag.NewFlagSet("relay", flag.ContinueOnError)
	rules := fs.String("rules", "", "the client's network file")
	dir := fs.String("dir", "", "where the sockets are offered: <client>/.airlock/run")
	pidfile := fs.String("pidfile", "", "written at the start, removed at the end")
	home := fs.String("home", "", "your real home, resolved: only sockets below it are served")
	var unsafe listFlag
	fs.Var(&unsafe, "unsafe", "a folder a workspace can write to (repeatable)")
	unsafeDir := fs.String("unsafe-dir", "", "folder with <client>.rw files: more such folders, read every time")
	check := fs.String("check", "", "only say whether this path would be served, and why not")
	if err := fs.Parse(args); err != nil {
		return err
	}
	relayHome, relayUnsafe, relayUnsafeDir = *home, unsafe, *unsafeDir
	if *check != "" {
		return relayAllowed(*check)
	}
	if *rules == "" || *dir == "" {
		return fmt.Errorf("relay needs --rules and --dir")
	}
	if st, err := os.Lstat(*dir); err != nil || !st.IsDir() {
		return fmt.Errorf("%s is not a folder", *dir)
	}
	if *pidfile != "" {
		if err := os.WriteFile(*pidfile, []byte(strconv.Itoa(os.Getpid())+"\n"), 0o600); err != nil {
			return err
		}
		defer os.Remove(*pidfile)
	}
	r := &sockRelay{dir: *dir, ls: map[string]*net.UnixListener{}}
	defer r.closeAll()
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		// the volume was taken away under us: nothing left to serve
		if st, err := os.Lstat(*dir); err != nil || !st.IsDir() {
			return nil
		}
		r.sync(relayTargets(*rules))
		select {
		case <-sig:
			return nil
		case <-tick.C:
		}
	}
}
