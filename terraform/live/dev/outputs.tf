output "databases" {
  description = "Endpoint and password secret for each database, handed back to the owning team."
  value = {
    for name, db in module.database : name => {
      endpoint   = db.endpoint
      port       = db.port
      secret_arn = db.master_user_secret_arn
    }
  }
}
