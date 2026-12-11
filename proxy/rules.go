package main

import (
	"bufio"
	"fmt"
	"io"
	"net/netip"
	"os"
	"regexp"
	"strconv"
	"strings"
)

// A rule names a host (exact, or "*.example.com" for every subdomain) and a
// port: "" means 80 and 443, "*" any port, otherwise one number.
type rule struct {
	host     string
	wildcard bool
	port     string
}

type ruleSet struct {
	mode  string // log | ask | enforce
	allow []rule
	deny  []rule
	ports []int // local ports the workspace may reach directly (used by airlock, not by the proxy)
}

var hostRe = regexp.MustCompile(`^[a-z0-9]([a-z0-9._-]*[a-z0-9])?$`)

// cleanHost lowercases a host name and checks that it is a plain DNS name or
// an IP literal. Everything the proxy logs or shows went through here.
func cleanHost(h string) (string, bool) {
	h = strings.ToLower(strings.TrimSuffix(h, "."))
	h = strings.TrimSuffix(strings.TrimPrefix(h, "["), "]")
	if h == "" || len(h) > 253 {
		return "", false
	}
	if a, err := netip.ParseAddr(h); err == nil {
		if a.Zone() != "" {
			return "", false
		}
		return a.Unmap().String(), true
	}
	if !hostRe.MatchString(h) || strings.Contains(h, "..") {
		return "", false
	}
	return h, true
}

func cleanPort(p string) (string, bool) {
	n, err := strconv.Atoi(p)
	if err != nil || n < 1 || n > 65535 || strconv.Itoa(n) != p {
		return "", false
	}
	return p, true
}

// parseRule reads "host", "host:port", "host:*", "*.host[:port]" or "[v6]:port".
func parseRule(s string) (rule, error) {
	var r rule
	s = strings.ToLower(strings.TrimSpace(s))
	if strings.HasPrefix(s, "*.") {
		r.wildcard = true
		s = s[2:]
	}
	host, port := s, ""
	if strings.HasPrefix(s, "[") {
		end := strings.Index(s, "]")
		if end < 0 {
			return r, fmt.Errorf("bad host %q", s)
		}
		host = s[:end+1]
		rest := s[end+1:]
		if rest != "" {
			if !strings.HasPrefix(rest, ":") {
				return r, fmt.Errorf("bad host %q", s)
			}
			port = rest[1:]
		}
	} else if i := strings.LastIndex(s, ":"); i >= 0 && strings.Count(s, ":") == 1 {
		host, port = s[:i], s[i+1:]
	}
	h, ok := cleanHost(host)
	if !ok {
		return r, fmt.Errorf("bad host %q", host)
	}
	if _, err := netip.ParseAddr(h); err == nil && r.wildcard {
		return r, fmt.Errorf("no wildcard on an address: %q", s)
	}
	r.host = h
	if port != "" && port != "*" {
		if _, ok := cleanPort(port); !ok {
			return r, fmt.Errorf("bad port %q", port)
		}
	}
	r.port = port
	return r, nil
}

func (r rule) String() string {
	h := r.host
	if strings.Contains(h, ":") {
		h = "[" + h + "]"
	}
	if r.wildcard {
		h = "*." + h
	}
	if r.port != "" {
		h += ":" + r.port
	}
	return h
}

func (r rule) matches(host, port string) bool {
	switch r.port {
	case "*":
	case "":
		if port != "80" && port != "443" {
			return false
		}
	default:
		if port != r.port {
			return false
		}
	}
	if r.wildcard {
		return strings.HasSuffix(host, "."+r.host)
	}
	return host == r.host
}

// parse adds the lines of one file. Unknown or broken lines are returned as
// errors and otherwise ignored: a typo must never widen the list.
func (rs *ruleSet) parse(in io.Reader, defaults bool) []error {
	var errs []error
	sc := bufio.NewScanner(in)
	n := 0
	for sc.Scan() {
		n++
		line := strings.TrimSpace(sc.Text())
		if i := strings.Index(line, "#"); i >= 0 {
			line = strings.TrimSpace(line[:i])
		}
		f := strings.Fields(line)
		if len(f) == 0 {
			continue
		}
		if len(f) != 2 {
			errs = append(errs, fmt.Errorf("line %d: expected two words", n))
			continue
		}
		switch f[0] {
		case "mode":
			if defaults {
				continue
			}
			switch f[1] {
			case "log", "ask", "enforce", "off":
				rs.mode = f[1]
			default:
				rs.mode = "enforce"
				errs = append(errs, fmt.Errorf("line %d: unknown mode %q, using enforce", n, f[1]))
			}
		case "allow", "deny":
			r, err := parseRule(f[1])
			if err != nil {
				errs = append(errs, fmt.Errorf("line %d: %v", n, err))
				continue
			}
			if f[0] == "allow" {
				rs.allow = append(rs.allow, r)
			} else {
				rs.deny = append(rs.deny, r)
			}
		case "port":
			if p, ok := cleanPort(f[1]); ok {
				v, _ := strconv.Atoi(p)
				rs.ports = append(rs.ports, v)
			} else {
				errs = append(errs, fmt.Errorf("line %d: bad port %q", n, f[1]))
			}
		case "socket": // a Unix socket for the Seatbelt profile; airlock reads it
		default:
			errs = append(errs, fmt.Errorf("line %d: unknown word %q", n, f[0]))
		}
	}
	return errs
}

// loadRules reads the defaults for all clients and then the client's own file.
// A missing file is an empty file. Without a mode line the mode airlock passed
// applies; anything unclear becomes "enforce", the strict reading.
func loadRules(defaultsFile, rulesFile, fallback string) (*ruleSet, []error) {
	rs := &ruleSet{}
	var errs []error
	for i, name := range []string{defaultsFile, rulesFile} {
		if name == "" {
			continue
		}
		f, err := os.Open(name)
		if err != nil {
			if !os.IsNotExist(err) {
				errs = append(errs, err)
			}
			continue
		}
		for _, e := range rs.parse(f, i == 0) {
			errs = append(errs, fmt.Errorf("%s: %v", name, e))
		}
		f.Close()
	}
	if rs.mode == "" {
		rs.mode = fallback
	}
	switch rs.mode {
	case "log", "ask", "enforce":
	case "off": // the session was started with a proxy, so it stays behind it
		rs.mode = "log"
	default:
		rs.mode = "enforce"
	}
	return rs, errs
}

// decide returns "allow", "deny" or "unknown" for a cleaned host and port,
// and the rule that decided. A deny line always wins.
func (rs *ruleSet) decide(host, port string) (string, string) {
	for _, r := range rs.deny {
		if r.matches(host, port) {
			return "deny", "deny " + r.String()
		}
	}
	for _, r := range rs.allow {
		if r.matches(host, port) {
			return "allow", "allow " + r.String()
		}
	}
	return "unknown", ""
}

// asRule is how a target is written into the list: without the port when it
// is one of the two web ports.
func asRule(host, port string) string {
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	if port == "80" || port == "443" {
		return host
	}
	return host + ":" + port
}
