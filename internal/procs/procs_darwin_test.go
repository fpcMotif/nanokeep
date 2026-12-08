package procs

import (
	"bufio"
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"unsafe"
)

type psRow struct {
	ppid  int32
	uid   uint32
	ucomm string
}

func psSnapshot(t *testing.T) map[int32]psRow {
	t.Helper()
	out, err := exec.Command("/bin/ps", "-axo", "pid=,ppid=,uid=,ucomm=").Output()
	if err != nil {
		t.Fatalf("ps: %v", err)
	}
	rows := map[int32]psRow{}
	sc := bufio.NewScanner(bytes.NewReader(out))
	for sc.Scan() {
		f := strings.Fields(sc.Text())
		if len(f) < 4 {
			continue
		}
		pid, _ := strconv.ParseInt(f[0], 10, 32)
		ppid, _ := strconv.ParseInt(f[1], 10, 32)
		uid, _ := strconv.ParseUint(f[2], 10, 32)
		rows[int32(pid)] = psRow{ppid: int32(ppid), uid: uint32(uid), ucomm: strings.Join(f[3:], " ")}
	}
	return rows
}

func mustRead(t *testing.T) map[int32]Raw {
	t.Helper()
	rows, err := Read()
	if err != nil {
		t.Fatal(err)
	}
	byPID := make(map[int32]Raw, len(rows))
	for _, r := range rows {
		byPID[r.PID] = r
	}
	return byPID
}

func TestReadMatchesPS(t *testing.T) {
	before := psSnapshot(t)
	rows := mustRead(t)
	after := psSnapshot(t)

	self, ok := rows[int32(os.Getpid())]
	if !ok || !self.Known || self.Footprint == 0 || self.Threads == 0 || self.Path == "" {
		t.Errorf("own process row is missing or incomplete: %+v", self)
	}
	compared := 0
	for pid, r := range rows {
		b, okB := before[pid]
		a, okA := after[pid]
		if !okB || !okA || b != a {
			continue
		}
		compared++
		if r.PPID != b.ppid || r.UID != b.uid {
			t.Errorf("pid %d: ppid %d uid %d, ps says ppid %d uid %d", pid, r.PPID, r.UID, b.ppid, b.uid)
		}
		if !strings.HasPrefix(b.ucomm, r.Comm) && !strings.HasPrefix(r.Comm, b.ucomm) {
			t.Errorf("pid %d: comm %q, ps says %q", pid, r.Comm, b.ucomm)
		}
	}
	if compared < 100 {
		t.Errorf("compared %d processes with ps, want at least 100", compared)
	}
	t.Logf("rows %d, compared with ps %d", len(rows), compared)
}

type refRow struct {
	footprint, cpuNs uint64
	threads          int32
}

func runReference(t *testing.T, pids []int32) map[int32]refRow {
	t.Helper()
	swiftc, err := exec.LookPath("swiftc")
	if err != nil {
		t.Skip("swiftc not found")
	}
	bin := filepath.Join(t.TempDir(), "sampler_ref")
	if out, err := exec.Command(swiftc, "-O", "-o", bin, "testdata/sampler_ref.swift").CombinedOutput(); err != nil {
		t.Fatalf("swiftc: %v\n%s", err, out)
	}
	var in bytes.Buffer
	for _, pid := range pids {
		fmt.Fprintln(&in, pid)
	}
	cmd := exec.Command(bin)
	cmd.Stdin = &in
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("reference: %v", err)
	}
	rows := map[int32]refRow{}
	sc := bufio.NewScanner(bytes.NewReader(out))
	for sc.Scan() {
		var pid int32
		var r refRow
		if _, err := fmt.Sscanf(sc.Text(), "%d\t%d\t%d\t%d", &pid, &r.footprint, &r.cpuNs, &r.threads); err != nil {
			t.Fatalf("reference line %q: %v", sc.Text(), err)
		}
		rows[pid] = r
	}
	return rows
}

func within(v, lo, hi uint64, slack float64) bool {
	lo, hi = min(lo, hi), max(lo, hi)
	return float64(v) >= float64(lo)*(1-slack) && float64(v) <= float64(hi)*(1+slack)
}

func TestReadMatchesSwiftSampler(t *testing.T) {
	const slack = 0.01
	first := mustRead(t)
	var pids []int32
	for pid, r := range first {
		if r.Known {
			pids = append(pids, pid)
		}
	}
	ref := runReference(t, pids)
	second := mustRead(t)

	var compared, memChecked int
	for pid, want := range ref {
		a, okA := first[pid]
		b, okB := second[pid]
		if !okA || !okB || !b.Known || a.Start != b.Start {
			continue
		}
		compared++
		if !within(want.cpuNs, a.CPUTimeNs, b.CPUTimeNs, slack) {
			t.Errorf("pid %d: Swift cpu %d ns, Go read %d then %d", pid, want.cpuNs, a.CPUTimeNs, b.CPUTimeNs)
		}
		if within(a.Footprint, b.Footprint, b.Footprint, slack) {
			memChecked++
			if !within(want.footprint, a.Footprint, b.Footprint, slack) {
				t.Errorf("pid %d: Swift footprint %d, Go read %d then %d", pid, want.footprint, a.Footprint, b.Footprint)
			}
		}
		if a.Threads == b.Threads && want.threads != a.Threads {
			t.Errorf("pid %d: Swift threads %d, Go read %d twice", pid, want.threads, a.Threads)
		}
	}
	if compared < 100 {
		t.Errorf("compared %d processes with the Swift sampler, want at least 100", compared)
	}
	t.Logf("compared %d processes, footprint stable in %d", compared, memChecked)
}

func TestStructSizesMatchSDK(t *testing.T) {
	if got := unsafe.Sizeof(rusage{}); got != 464 {
		t.Errorf("rusage_info_v6 size %d, SDK says 464", got)
	}
	if got := unsafe.Sizeof(taskInfo{}); got != 96 {
		t.Errorf("proc_taskinfo size %d, SDK says 96", got)
	}
}
