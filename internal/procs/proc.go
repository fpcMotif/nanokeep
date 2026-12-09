package procs

import (
	"fmt"
	"path"
	"strings"
)

type Proc struct {
	PID       int32
	PPID      int32
	UID       uint32
	Name      string
	Bundle    string
	User      string
	CPU       float64
	Memory    uint64
	Threads   int32
	CPUTimeNs uint64
	DiskRate  float64
	Known     bool
	Start     uint64
	UUID      [16]byte
}

const appDir = ".app/"

func OuterBundle(p string) string {
	end := strings.Index(p, appDir)
	if end < 0 {
		return ""
	}
	return p[:end+len(appDir)-1]
}

func DisplayName(p string) string {
	if end := strings.LastIndex(p, appDir); end >= 0 {
		return p[strings.LastIndexByte(p[:end], '/')+1 : end]
	}
	return path.Base(p)
}

func Bytes(n uint64) string {
	units := [...]string{"B", "KB", "MB", "GB", "TB"}
	v := float64(n)
	u := 0
	for v >= 1000 && u+1 < len(units) {
		v /= 1000
		u++
	}
	switch {
	case u == 0:
		return fmt.Sprintf("%d B", n)
	case v >= 100:
		return fmt.Sprintf("%.0f %s", v, units[u])
	default:
		return fmt.Sprintf("%.1f %s", v, units[u])
	}
}

func Duration(ns uint64) string {
	totalCS := ns / 10_000_000
	secs := totalCS / 100
	h, m, s := secs/3600, secs%3600/60, secs%60
	if h > 0 {
		return fmt.Sprintf("%d:%02d:%02d", h, m, s)
	}
	return fmt.Sprintf("%d:%02d.%02d", m, s, totalCS%100)
}
