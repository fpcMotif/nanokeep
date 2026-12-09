package procs

import "time"

type mark struct {
	start  uint64
	timeNs uint64
	disk   uint64
}

type Sampler struct {
	userName func(uint32) string
	users    map[uint32]string
	prev     map[int32]mark
	wall     time.Time
}

func NewSampler(userName func(uint32) string) *Sampler {
	return &Sampler{userName: userName, users: map[uint32]string{}, prev: map[int32]mark{}}
}

func (s *Sampler) user(uid uint32) string {
	if u, ok := s.users[uid]; ok {
		return u
	}
	u := s.userName(uid)
	s.users[uid] = u
	return u
}

func (s *Sampler) Update(raws []Raw, now time.Time) []Proc {
	wall := now.Sub(s.wall)
	sampled := !s.wall.IsZero() && wall > 0
	next := make(map[int32]mark, len(raws))
	out := make([]Proc, 0, len(raws))
	for _, r := range raws {
		full := r.Path
		if full == "" {
			full = r.Comm
		}
		p := Proc{
			PID:    r.PID,
			PPID:   r.PPID,
			UID:    r.UID,
			Name:   DisplayName(full),
			Bundle: OuterBundle(full),
			User:   s.user(r.UID),
			Known:  r.Known,
			Start:  r.Start,
			UUID:   r.UUID,
		}
		if r.Known {
			p.Memory = r.Footprint
			p.Threads = r.Threads
			p.CPUTimeNs = r.CPUTimeNs
			if before, ok := s.prev[r.PID]; ok && sampled && before.start == r.Start {
				p.CPU = float64(r.CPUTimeNs-min(r.CPUTimeNs, before.timeNs)) / float64(wall.Nanoseconds()) * 100
				p.DiskRate = float64(r.DiskBytes-min(r.DiskBytes, before.disk)) / wall.Seconds()
			}
			next[r.PID] = mark{start: r.Start, timeNs: r.CPUTimeNs, disk: r.DiskBytes}
		}
		out = append(out, p)
	}
	s.prev = next
	s.wall = now
	return out
}
