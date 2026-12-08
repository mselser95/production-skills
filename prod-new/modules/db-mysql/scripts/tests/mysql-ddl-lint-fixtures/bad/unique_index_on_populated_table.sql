SET SESSION lock_wait_timeout = 5;
CREATE UNIQUE INDEX ux_o_ref ON orders (ref) ALGORITHM=INPLACE LOCK=NONE;
