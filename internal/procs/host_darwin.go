package procs

import (
	"os"
	"os/user"
	"strconv"
	"sync"
	"syscall"
	"unsafe"

	"github.com/ebitengine/purego"
	"github.com/ebitengine/purego/objc"
	"golang.org/x/sys/unix"
)

func UserName(uid uint32) string {
	id := strconv.FormatUint(uint64(uid), 10)
	if u, err := user.LookupId(id); err == nil && u.Username != "" {
		return u.Username
	}
	return id
}

func SameProcess(pid int32, start uint64, uuid [16]byte) bool {
	l, err := loadLibproc()
	if err != nil {
		return false
	}
	var ru rusage
	if l.pidRusage(pid, rusageInfoV6, unsafe.Pointer(&ru)) != 0 {
		return false
	}
	return ru.ProcStartAbstime == start && ru.UUID == uuid
}

var loadAppKit = sync.OnceValue(func() error {
	_, err := purego.Dlopen("/System/Library/Frameworks/AppKit.framework/AppKit", purego.RTLD_NOW|purego.RTLD_GLOBAL)
	return err
})

func TerminateApp(pid int32, bundle string) bool {
	if loadAppKit() != nil {
		return false
	}
	pool := objc.ID(objc.GetClass("NSAutoreleasePool")).Send(objc.RegisterName("new"))
	defer pool.Send(objc.RegisterName("drain"))
	running := objc.ID(objc.GetClass("NSRunningApplication")).Send(objc.RegisterName("runningApplicationWithProcessIdentifier:"), pid)
	if running == 0 {
		return false
	}
	url := running.Send(objc.RegisterName("bundleURL"))
	if url == 0 || unix.BytePtrToString(objc.Send[*byte](url.Send(objc.RegisterName("path")), objc.RegisterName("UTF8String"))) != bundle {
		return false
	}
	return objc.Send[bool](running, objc.RegisterName("terminate"))
}

func HostQuitter() Quitter {
	return Quitter{
		Self:   int32(os.Getpid()),
		UID:    uint32(os.Getuid()),
		Same:   SameProcess,
		Send:   func(pid int32, sig syscall.Signal) error { return syscall.Kill(int(pid), sig) },
		AskApp: TerminateApp,
	}
}
