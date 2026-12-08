package procs

import (
	"fmt"
	"sync"
	"unsafe"

	"github.com/ebitengine/purego"
	"golang.org/x/sys/unix"
)

type Raw struct {
	PID       int32
	PPID      int32
	UID       uint32
	Comm      string
	Path      string
	Known     bool
	Start     uint64
	UUID      [16]byte
	CPUTimeNs uint64
	Footprint uint64
	DiskBytes uint64
	EnergyNJ  uint64
	Threads   int32
}

const (
	procPidTaskInfo = 4
	rusageInfoV6    = 6
	maxPathLen      = 1024
)

type rusage struct {
	UUID                       [16]byte
	UserTime                   uint64
	SystemTime                 uint64
	PkgIdleWkups               uint64
	InterruptWkups             uint64
	Pageins                    uint64
	WiredSize                  uint64
	ResidentSize               uint64
	PhysFootprint              uint64
	ProcStartAbstime           uint64
	ProcExitAbstime            uint64
	ChildUserTime              uint64
	ChildSystemTime            uint64
	ChildPkgIdleWkups          uint64
	ChildInterruptWkups        uint64
	ChildPageins               uint64
	ChildElapsedAbstime        uint64
	DiskioBytesread            uint64
	DiskioByteswritten         uint64
	CPUTimeQos                 [7]uint64
	BilledSystemTime           uint64
	ServicedSystemTime         uint64
	LogicalWrites              uint64
	LifetimeMaxPhysFootprint   uint64
	Instructions               uint64
	Cycles                     uint64
	BilledEnergy               uint64
	ServicedEnergy             uint64
	IntervalMaxPhysFootprint   uint64
	RunnableTime               uint64
	Flags                      uint64
	UserPtime                  uint64
	SystemPtime                uint64
	Pinstructions              uint64
	Pcycles                    uint64
	EnergyNJ                   uint64
	PenergyNJ                  uint64
	SecureTimeInSystem         uint64
	SecurePtimeInSystem        uint64
	NeuralFootprint            uint64
	LifetimeMaxNeuralFootprint uint64
	IntervalMaxNeuralFootprint uint64
	Reserved                   [9]uint64
}

type taskInfo struct {
	VirtualSize      uint64
	ResidentSize     uint64
	TotalUser        uint64
	TotalSystem      uint64
	ThreadsUser      uint64
	ThreadsSystem    uint64
	Policy           int32
	Faults           int32
	Pageins          int32
	CowFaults        int32
	MessagesSent     int32
	MessagesReceived int32
	SyscallsMach     int32
	SyscallsUnix     int32
	Csw              int32
	Threadnum        int32
	Numrunning       int32
	Priority         int32
}

type libproc struct {
	pidRusage    func(pid, flavor int32, buf unsafe.Pointer) int32
	pidInfo      func(pid, flavor int32, arg uint64, buf unsafe.Pointer, size int32) int32
	pidPath      func(pid int32, buf unsafe.Pointer, size uint32) int32
	numer, denom uint64
}

var loadLibproc = sync.OnceValues(func() (*libproc, error) {
	lib, err := purego.Dlopen("/usr/lib/libSystem.B.dylib", purego.RTLD_NOW|purego.RTLD_GLOBAL)
	if err != nil {
		return nil, fmt.Errorf("load libSystem: %w", err)
	}
	var l libproc
	var timebase func(info unsafe.Pointer) int32
	purego.RegisterLibFunc(&l.pidRusage, lib, "proc_pid_rusage")
	purego.RegisterLibFunc(&l.pidInfo, lib, "proc_pidinfo")
	purego.RegisterLibFunc(&l.pidPath, lib, "proc_pidpath")
	purego.RegisterLibFunc(&timebase, lib, "mach_timebase_info")
	tb := [2]uint32{1, 1}
	timebase(unsafe.Pointer(&tb))
	l.numer, l.denom = uint64(tb[0]), max(1, uint64(tb[1]))
	return &l, nil
})

func Read() ([]Raw, error) {
	l, err := loadLibproc()
	if err != nil {
		return nil, err
	}
	kinfos, err := unix.SysctlKinfoProcSlice("kern.proc.all")
	if err != nil {
		return nil, fmt.Errorf("sysctl kern.proc.all: %w", err)
	}
	rows := make([]Raw, 0, len(kinfos))
	var ru rusage
	var ti taskInfo
	var path [maxPathLen]byte
	for i := range kinfos {
		k := &kinfos[i]
		pid := k.Proc.P_pid
		if pid <= 0 {
			continue
		}
		r := Raw{
			PID:  pid,
			PPID: k.Eproc.Ppid,
			UID:  k.Eproc.Ucred.Uid,
			Comm: unix.ByteSliceToString(k.Proc.P_comm[:]),
		}
		if n := l.pidPath(pid, unsafe.Pointer(&path[0]), maxPathLen); n > 0 {
			r.Path = string(path[:n])
		}
		if l.pidRusage(pid, rusageInfoV6, unsafe.Pointer(&ru)) == 0 {
			r.Known = true
			r.Start = ru.ProcStartAbstime
			r.UUID = ru.UUID
			r.CPUTimeNs = (ru.UserTime + ru.SystemTime) * l.numer / l.denom
			r.Footprint = ru.PhysFootprint
			r.DiskBytes = ru.DiskioBytesread + ru.DiskioByteswritten
			r.EnergyNJ = ru.EnergyNJ
			size := int32(unsafe.Sizeof(ti))
			if l.pidInfo(pid, procPidTaskInfo, 0, unsafe.Pointer(&ti), size) == size {
				r.Threads = ti.Threadnum
			}
		}
		rows = append(rows, r)
	}
	return rows, nil
}
