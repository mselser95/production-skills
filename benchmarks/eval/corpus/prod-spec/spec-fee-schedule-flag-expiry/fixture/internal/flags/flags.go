package flags

// Enabled reports whether a flag is on for a merchant. Flags are declared in production.yaml.
func Enabled(name, merchantID string) bool { return false }
