package hits

// Key is the counter key of a request: method and route pattern.
func Key(method, route string) string {
	return method + " " + route
}
