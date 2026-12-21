package journal

// Entry is posted once; Lines are never edited after Post.
type Entry struct {
	ID     string
	Lines  []Line
	Posted bool
}

type Line struct {
	Account string
	Cents   int64 // debit positive, credit negative
}

func (e *Entry) Balanced() bool {
	var s int64
	for _, l := range e.Lines {
		s += l.Cents
	}
	return s == 0
}
