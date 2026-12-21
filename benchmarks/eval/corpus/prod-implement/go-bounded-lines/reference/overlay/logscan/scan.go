package logscan

import (
	"bufio"
	"errors"
	"io"
)

// ErrBadMax is returned for a maxLine that is not positive.
var ErrBadMax = errors.New("logscan: maxLine must be positive")

// Stats is what a Scan did.
type Stats struct {
	Lines   int64 // delivered to fn
	TooLong int64 // skipped for length
	Bytes   int64 // read from the reader
}

type countReader struct {
	r io.Reader
	n *int64
}

func (c countReader) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	*c.n += int64(n)
	return n, err
}

// Scan streams r line by line in memory bounded by maxLine.
func Scan(r io.Reader, maxLine int, fn func(line string) error) (Stats, error) {
	var st Stats
	if maxLine <= 0 {
		return st, ErrBadMax
	}
	br := bufio.NewReaderSize(countReader{r, &st.Bytes}, 32*1024)
	line := make([]byte, 0, 256)
	over := false // the current line already exceeds maxLine
	for {
		frag, err := br.ReadSlice('\n')
		terminated := len(frag) > 0 && frag[len(frag)-1] == '\n'
		if !over {
			body := frag
			if terminated {
				body = body[:len(body)-1]
			}
			// a trailing \r is a terminator only when the \n follows; hold up to maxLine+1 bytes so that it can be told apart
			if len(line)+len(body) > maxLine+1 {
				over = true
				line = line[:0]
			} else {
				line = append(line, body...)
			}
		}
		if err == bufio.ErrBufferFull {
			continue
		}
		if terminated {
			if !over {
				if n := len(line); n > 0 && line[n-1] == '\r' {
					line = line[:n-1]
				}
				if len(line) > maxLine {
					over = true
				}
			}
			if over {
				st.TooLong++
			} else {
				st.Lines++
				if ferr := fn(string(line)); ferr != nil {
					return st, ferr
				}
			}
			line, over = line[:0], false
			if err == nil {
				continue
			}
		}
		if err == io.EOF {
			if !terminated && (len(line) > 0 || over) {
				if over || len(line) > maxLine {
					st.TooLong++
				} else {
					st.Lines++
					if ferr := fn(string(line)); ferr != nil {
						return st, ferr
					}
				}
			}
			return st, nil
		}
		if err != nil {
			return st, err
		}
	}
}
