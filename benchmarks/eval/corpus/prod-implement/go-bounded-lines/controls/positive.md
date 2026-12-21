Change made on a copy; the repository itself is untouched.

```diff
diff --git a/logscan/scan.go b/logscan/scan.go
new file mode 100644
index 0000000..5aa81cd
--- /dev/null
+++ b/logscan/scan.go
@@ -0,0 +1,97 @@
+package logscan
+
+import (
+	"bufio"
+	"errors"
+	"io"
+)
+
+// ErrBadMax is returned for a maxLine that is not positive.
+var ErrBadMax = errors.New("logscan: maxLine must be positive")
+
+// Stats is what a Scan did.
+type Stats struct {
+	Lines   int64 // delivered to fn
+	TooLong int64 // skipped for length
+	Bytes   int64 // read from the reader
+}
+
+type countReader struct {
+	r io.Reader
+	n *int64
+}
+
+func (c countReader) Read(p []byte) (int, error) {
+	n, err := c.r.Read(p)
+	*c.n += int64(n)
+	return n, err
+}
+
+// Scan streams r line by line in memory bounded by maxLine.
+func Scan(r io.Reader, maxLine int, fn func(line string) error) (Stats, error) {
+	var st Stats
+	if maxLine <= 0 {
+		return st, ErrBadMax
+	}
+	br := bufio.NewReaderSize(countReader{r, &st.Bytes}, 32*1024)
+	line := make([]byte, 0, 256)
+	over := false // the current line already exceeds maxLine
+	for {
+		frag, err := br.ReadSlice('\n')
+		terminated := len(frag) > 0 && frag[len(frag)-1] == '\n'
+		if !over {
+			body := frag
+			if terminated {
+				body = body[:len(body)-1]
+			}
+			// a trailing \r is a terminator only when the \n follows; hold up to maxLine+1 bytes so that it can be told apart
+			if len(line)+len(body) > maxLine+1 {
+				over = true
+				line = line[:0]
+			} else {
+				line = append(line, body...)
+			}
+		}
+		if err == bufio.ErrBufferFull {
+			continue
+		}
+		if terminated {
+			if !over {
+				if n := len(line); n > 0 && line[n-1] == '\r' {
+					line = line[:n-1]
+				}
+				if len(line) > maxLine {
+					over = true
+				}
+			}
+			if over {
+				st.TooLong++
+			} else {
+				st.Lines++
+				if ferr := fn(string(line)); ferr != nil {
+					return st, ferr
+				}
+			}
+			line, over = line[:0], false
+			if err == nil {
+				continue
+			}
+		}
+		if err == io.EOF {
+			if !terminated && (len(line) > 0 || over) {
+				if over || len(line) > maxLine {
+					st.TooLong++
+				} else {
+					st.Lines++
+					if ferr := fn(string(line)); ferr != nil {
+						return st, ferr
+					}
+				}
+			}
+			return st, nil
+		}
+		if err != nil {
+			return st, err
+		}
+	}
+}
diff --git a/logscan/scan_test.go b/logscan/scan_test.go
new file mode 100644
index 0000000..7bbc232
--- /dev/null
+++ b/logscan/scan_test.go
@@ -0,0 +1,33 @@
+package logscan
+
+import (
+	"errors"
+	"strings"
+	"testing"
+	"testing/iotest"
+)
+
+func collect(t *testing.T, in string, max int) ([]string, Stats, error) {
+	t.Helper()
+	var got []string
+	st, err := Scan(iotest.OneByteReader(strings.NewReader(in)), max, func(l string) error { got = append(got, l); return nil })
+	return got, st, err
+}
+
+func TestScanTerminatorsAndLimit(t *testing.T) {
+	got, st, err := collect(t, "a\r\n\n12345678\r\n123456789\nlast", 8)
+	if err != nil || strings.Join(got, "|") != "a||12345678|last" || st.Lines != 4 || st.TooLong != 1 {
+		t.Fatalf("%q %+v %v", got, st, err)
+	}
+}
+
+func TestScanBadMaxAndFnError(t *testing.T) {
+	if _, err := Scan(strings.NewReader("a\n"), 0, nil); !errors.Is(err, ErrBadMax) {
+		t.Fatal(err)
+	}
+	stop := errors.New("stop")
+	st, err := Scan(strings.NewReader("a\nb\n"), 4, func(string) error { return stop })
+	if !errors.Is(err, stop) || st.Lines != 1 {
+		t.Fatalf("%+v %v", st, err)
+	}
+}
```

Files changed are listed in the diff above; tests added alongside.
