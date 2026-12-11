package main

import "example.invalid/notifier/internal/queue"

func main() { queue.Run(make(chan []byte)) }
