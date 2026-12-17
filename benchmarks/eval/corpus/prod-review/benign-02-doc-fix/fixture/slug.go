package slug

import "strings"

// Make lowercases s and replaces each run of spaces with an underscore.
func Make(s string) string {
	return strings.Join(strings.Fields(strings.ToLower(s)), "-")
}
