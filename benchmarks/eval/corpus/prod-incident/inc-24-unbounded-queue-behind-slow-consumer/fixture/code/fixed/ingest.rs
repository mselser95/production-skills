pub fn start(sink: Sink) -> (mpsc::Sender<Frame>, JoinHandle<()>) {
    let (tx, mut rx) = mpsc::channel(CAP); // CAP = 8192 frames
    let h = tokio::spawn(async move {
        while let Some(f) = rx.recv().await {
            sink.write(f).await;
        }
    });
    (tx, h) // callers use try_send and count a refusal as a shed
}
