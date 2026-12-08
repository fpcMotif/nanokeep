package main

import (
	"fmt"
	"os"
	"strings"

	"github.com/fpcMotif/nanokeep/internal/procs"
)

func main() {
	rows, err := procs.Read()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	var out strings.Builder
	out.WriteString("pid\tppid\tuid\tknown\tthreads\tfootprint\tcpu_ns\tdisk\tcomm\tpath\n")
	for _, r := range rows {
		fmt.Fprintf(&out, "%d\t%d\t%d\t%t\t%d\t%d\t%d\t%d\t%s\t%s\n",
			r.PID, r.PPID, r.UID, r.Known, r.Threads, r.Footprint, r.CPUTimeNs, r.DiskBytes, r.Comm, r.Path)
	}
	if _, err := os.Stdout.WriteString(out.String()); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
