module "sqs" {
  source = "../../modules/sqs-queue"

  queues = var.queues
  tags   = { service = "example" }
}
