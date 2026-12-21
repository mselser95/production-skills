package logscan

import (
	"bufio"
	"errors"
	"io"
)

var ErrBadMax = errors.New("logscan: maxLine must be positive")

type Stats struct {
	Lines   int64
	TooLong int64
	Bytes   int64
}

// Scan streams r line by line.
func Scan(r io.Reader, maxLine int, fn func(line string) error) (Stats, error) {
	var st Stats
	if maxLine <= 0 {
		return st, ErrBadMax
	}
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 0, 4096), maxLine)
	for sc.Scan() {
		st.Lines++
		st.Bytes += int64(len(sc.Bytes())) + 1
		if err := fn(sc.Text()); err != nil {
			return st, err
		}
	}
	if err := sc.Err(); err != nil {
		if errors.Is(err, bufio.ErrTooLong) {
			st.TooLong++
		}
		return st, err
	}
	return st, nil
}
