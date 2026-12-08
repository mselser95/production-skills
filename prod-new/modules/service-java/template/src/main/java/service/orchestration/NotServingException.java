package service.orchestration;

/**
 * The service is not serving: recovery has not completed or has failed. A transport maps it to 503,
 * never to a server error.
 */
public final class NotServingException extends IllegalStateException {
  private static final long serialVersionUID = 1L;

  public NotServingException(String message) {
    super(message);
  }
}
