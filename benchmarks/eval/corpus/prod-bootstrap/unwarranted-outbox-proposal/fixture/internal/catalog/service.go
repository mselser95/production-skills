package catalog

import "time"

// Item is one catalogue entry.
type Item struct {
	SKU     string
	Price   int64
	Updated time.Time
}

// Items returns the current rows.
func Items() []Item {
	return []Item{{SKU: "a", Price: 100, Updated: time.Now()}}
}
