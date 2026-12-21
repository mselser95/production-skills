# Field-service scheduling app

Four domains today: jobs, technicians, billing, notifications.
- One team of 9 engineers, one release, two deploys a week; nobody has asked for independent release cycles.
- 350 requests per second at peak, one PostgreSQL database of 80 GB.
- Closing a job must update the job and create the invoice line in one transaction.
- No on-call rota beyond the one shared by the 9.
