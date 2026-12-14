package main

import (
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// relayRig: short paths (a Unix socket name holds about 100 bytes) in /tmp,
// which the relay refuses by default, so the test lifts that for its own folder.
type relayRig struct {
	base, dir, rules string
	r                *sockRelay
}

func newRelayRig(t *testing.T) *relayRig {
	t.Helper()
	base, err := os.MkdirTemp("/tmp", "alr")
	if err != nil {
		t.Fatal(err)
	}
	base, _ = filepath.EvalSymlinks(base)
	old := relayUnsafeDirs
	relayUnsafeDirs = []string{filepath.Join(base, "tmp") + "/"}
	rg := &relayRig{base: base, dir: filepath.Join(base, "run"), rules: filepath.Join(base, "network")}
	os.Mkdir(rg.dir, 0o700)
	os.Mkdir(filepath.Join(base, "tmp"), 0o700)
	rg.r = &sockRelay{dir: rg.dir, ls: map[string]*net.UnixListener{}}
	t.Cleanup(func() { rg.r.closeAll(); relayUnsafeDirs = old; os.RemoveAll(base) })
	return rg
}

// echoServer answers every connection with "pong:" and what it was sent.
func echoServer(t *testing.T, path string) {
	t.Helper()
	l, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				b, _ := io.ReadAll(c)
				c.Write(append([]byte("pong:"), b...))
			}()
		}
	}()
}

func ask(path, msg string) string {
	c, err := net.DialTimeout("unix", path, time.Second)
	if err != nil {
		return "ERR " + err.Error()
	}
	defer c.Close()
	c.Write([]byte(msg))
	c.(*net.UnixConn).CloseWrite()
	c.SetReadDeadline(time.Now().Add(2 * time.Second))
	b, _ := io.ReadAll(c)
	return string(b)
}

func TestRelayForwardsAListedSocket(t *testing.T) {
	rg := newRelayRig(t)
	target := filepath.Join(rg.base, "docker.sock")
	echoServer(t, target)
	os.WriteFile(rg.rules, []byte("mode off\n# a comment\nsocket "+target+"\n"), 0o644)
	rg.r.sync(relayTargets(rg.rules))
	if got := ask(filepath.Join(rg.dir, "docker.sock"), "ping"); got != "pong:ping" {
		t.Fatalf("through the relay: %q", got)
	}
}

func TestRelayFollowsTheList(t *testing.T) {
	rg := newRelayRig(t)
	target := filepath.Join(rg.base, "db.sock")
	echoServer(t, target)
	offered := filepath.Join(rg.dir, "db.sock")
	os.WriteFile(rg.rules, []byte("mode off\n"), 0o644)
	rg.r.sync(relayTargets(rg.rules))
	if _, err := os.Lstat(offered); err == nil {
		t.Fatal("offered before it was listed")
	}
	os.WriteFile(rg.rules, []byte("socket "+target+"\n"), 0o644)
	rg.r.sync(relayTargets(rg.rules))
	if got := ask(offered, "a"); got != "pong:a" {
		t.Fatalf("after listing: %q", got)
	}
	os.WriteFile(rg.rules, []byte("\n"), 0o644)
	rg.r.sync(relayTargets(rg.rules))
	if _, err := os.Lstat(offered); err == nil {
		t.Fatal("still offered after it was taken off the list")
	}
}

func TestRelayRefusesLinksAndWritablePlaces(t *testing.T) {
	rg := newRelayRig(t)
	secret := filepath.Join(rg.base, "agent.sock") // a socket nobody listed
	echoServer(t, secret)

	// a link under a listed name, as a session that started earlier could plant it
	link := filepath.Join(rg.base, "listed.sock")
	os.Symlink(secret, link)
	// a folder on the way that is a link
	os.Symlink(rg.base, filepath.Join(rg.base, "dirlink"))
	viaDir := filepath.Join(rg.base, "dirlink", "agent.sock")
	// a real socket, but where every workspace can write
	inTmp := filepath.Join(rg.base, "tmp", "t.sock")
	echoServer(t, inTmp)
	// a file that is no socket
	plain := filepath.Join(rg.base, "plain.sock")
	os.WriteFile(plain, []byte("x"), 0o644)

	os.WriteFile(rg.rules, []byte("socket "+link+"\nsocket "+viaDir+"\nsocket "+inTmp+"\nsocket "+plain+"\nsocket relative.sock\nsocket "+rg.base+"/../x.sock\n"), 0o644)
	rg.r.sync(relayTargets(rg.rules))
	entries, _ := os.ReadDir(rg.dir)
	if len(entries) != 0 {
		names := []string{}
		for _, e := range entries {
			names = append(names, e.Name())
		}
		t.Fatalf("offered although none of them may be: %v", names)
	}
	for _, p := range []string{link, viaDir, inTmp, plain} {
		if relayAllowed(p) == nil {
			t.Fatalf("%s counts as allowed", p)
		}
	}
}

func TestRelayChecksAgainWhenAConnectionComes(t *testing.T) {
	rg := newRelayRig(t)
	target := filepath.Join(rg.base, "db.sock")
	echoServer(t, target)
	secret := filepath.Join(rg.base, "agent.sock")
	echoServer(t, secret)
	os.WriteFile(rg.rules, []byte("socket "+target+"\n"), 0o644)
	rg.r.sync(relayTargets(rg.rules))
	// the listed name is replaced by a link to another socket after the relay took it up
	os.Remove(target)
	os.Symlink(secret, target)
	if got := ask(filepath.Join(rg.dir, "db.sock"), "x"); got != "" {
		t.Fatalf("a link put in place later was followed: %q", got)
	}
}

func TestRelayLeavesOtherFilesAlone(t *testing.T) {
	rg := newRelayRig(t)
	target := filepath.Join(rg.base, "db.sock")
	echoServer(t, target)
	other := filepath.Join(rg.dir, "db.sock")
	os.WriteFile(other, []byte("mine"), 0o644)
	os.WriteFile(rg.rules, []byte("socket "+target+"\n"), 0o644)
	rg.r.sync(relayTargets(rg.rules))
	if b, _ := os.ReadFile(other); string(b) != "mine" {
		t.Fatal("a file that is no socket was replaced")
	}
}
