pub fn start(sink: Sink) -> (mpsc::UnboundedSender<Frame>, JoinHandle<()>) {
    let (tx, mut rx) = mpsc::unbounded_channel(); // no capacity
    let h = tokio::spawn(async move {
        while let Some(f) = rx.recv().await {
            sink.write(f).await; // slow under disk pressure
        }
    });
    (tx, h)
}
