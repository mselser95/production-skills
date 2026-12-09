module pgjobs/pgx

go 1.22

require (
	github.com/jackc/pgx/v5 v5.7.2
	pgjobs/core v0.0.0
)

replace pgjobs/core => ../core
