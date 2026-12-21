# Root cause

During a rolling deploy the orchestrator sent SIGTERM to a pod that held 14 accepted requests. The handler closed the server, which cuts every open connection, and exited with status 0, so the 14 requests were reset mid-flight. The deploy looked clean because the process exit was clean. Fix merged: on SIGTERM readiness fails first and the server shuts down gracefully with a 25 second drain. Nothing exported how many requests were in flight at exit, so dropped work was invisible.
