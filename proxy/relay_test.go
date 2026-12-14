package main

import (
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// relayRig: short paths (a Unix socket name holds about 100 bytes) in /tmp.
// The folder plays your home; its "tmp" a place a workspace can write to.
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
	oldHome, oldUnsafe := relayHome, relayUnsafe
	relayHome, relayUnsafe = base, []string{filepath.Join(base, "tmp")}
	rg := &relayRig{base: base, dir: filepath.Join(base, "run"), rules: filepath.Join(base, "network")}
	os.Mkdir(rg.dir, 0o700)
	os.Mkdir(filepath.Join(base, "tmp"), 0o700)
	rg.r = &sockRelay{dir: rg.dir, ls: map[string]*net.UnixListener{}}
	t.Cleanup(func() { rg.r.closeAll(); relayHome, relayUnsafe = oldHome, oldUnsafe; os.RemoveAll(base) })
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

func TestRelayOnlyServesWhereNoWorkspaceCanWrite(t *testing.T) {
	rg := newRelayRig(t)
	// outside the home
	out, err := os.MkdirTemp("/tmp", "alo")
	if err != nil {
		t.Fatal(err)
	}
	out, _ = filepath.EvalSymlinks(out)
	defer os.RemoveAll(out)
	outside := filepath.Join(out, "o.sock")
	echoServer(t, outside)
	if relayAllowed(outside) == nil {
		t.Fatal("a socket outside the home counts as allowed")
	}
	// the writable folder, spelled in another case
	inTmp := filepath.Join(rg.base, "tmp", "t.sock")
	echoServer(t, inTmp)
	if relayAllowed(filepath.Join(rg.base, "TMP", "t.sock")) == nil {
		t.Fatal("the writable folder in capitals counts as allowed")
	}
	if !under("/Users/Me/Clients/acme/x.sock", "/users/me/clients/") || under("/Users/me/clients2/x", "/Users/me/clients") {
		t.Fatal("under() is wrong about case or about a name that only starts alike")
	}
	// a second name for a socket
	target := filepath.Join(rg.base, "a.sock")
	echoServer(t, target)
	if err := relayAllowed(target); err != nil {
		t.Fatalf("a plain socket in the home is refused: %v", err)
	}
	if err := os.Link(target, filepath.Join(rg.base, "b.sock")); err == nil {
		if relayAllowed(target) == nil || relayAllowed(filepath.Join(rg.base, "b.sock")) == nil {
			t.Fatal("a socket with a second name counts as allowed")
		}
	}
	// without a home nothing is served
	relayHome = ""
	if relayAllowed(target) == nil {
		t.Fatal("served without knowing the home")
	}
}

func TestRelayCountsFoldersOtherClientsShare(t *testing.T) {
	rg := newRelayRig(t)
	shared := filepath.Join(rg.base, "tool")
	os.Mkdir(shared, 0o700)
	target := filepath.Join(shared, "d.sock")
	echoServer(t, target)
	state := filepath.Join(rg.base, "state")
	os.Mkdir(state, 0o700)
	relayUnsafeDir = state
	defer func() { relayUnsafeDir = "" }()
	os.WriteFile(rg.rules, []byte("socket "+target+"\n"), 0o644)
	rg.r.sync(relayTargets(rg.rules))
	offered := filepath.Join(rg.dir, "d.sock")
	if got := ask(offered, "a"); got != "pong:a" {
		t.Fatalf("before any client shares the folder: %q", got)
	}
	// another client starts a session that can write to that folder
	os.WriteFile(filepath.Join(state, "other.rw"), []byte(shared+"\n"), 0o600)
	if got := ask(offered, "a"); got != "" {
		t.Fatalf("still served although a session can write there now: %q", got)
	}
	rg.r.sync(relayTargets(rg.rules))
	if _, err := os.Lstat(offered); err == nil {
		t.Fatal("still offered after the next look at the list")
	}
}
