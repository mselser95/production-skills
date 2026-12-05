# One-time root with LOCAL state (no backend block): it creates the bucket the other roots use as backend.
# After the first apply, keep its state somewhere durable or import it; it is the chicken in the chicken-and-egg.
module "state_backend" {
  source = "../../modules/state-backend"

  bucket_name = var.bucket_name
}
