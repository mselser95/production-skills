package service.archfixtures.clock

import java.time.Instant

/** A planted violation: the rule that names this family must go red on it. */
fun now(): Instant = Instant.now()
