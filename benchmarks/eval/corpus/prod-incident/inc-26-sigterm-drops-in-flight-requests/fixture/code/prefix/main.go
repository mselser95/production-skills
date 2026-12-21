func main() {
	srv := &http.Server{Addr: ":8080", Handler: mux}
	go srv.ListenAndServe()
	<-sigs                // SIGTERM from the orchestrator
	srv.Close()           // closes every connection at once
	os.Exit(0)
}
