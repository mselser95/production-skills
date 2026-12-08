# Practices: the C++ service template (service-cpp)

Notes behind the choices in `template/`, checked on 2026-12-08 against the pinned images. Each choice states what would
reverse it. The README of the template carries the decisions, what a team gives up and what is not proven.

## Zero third-party dependencies

The service needs an HTTP/1.1 listener, a metrics text format and JSON log lines; the first is a few hundred lines on POSIX
sockets with hard limits, the others are string formatting. The test harness is 80 lines in the tree. That removes the
supply-chain problem C++ has no registry-level answer to: no lock, no deny list, no advisory feed to follow. Reversal: the
first dependency (a TLS stack, a real HTTP library) comes with a hash-pinned fetch (`URL` + `URL_HASH SHA256=`), a row in
`security/third-party.tsv`, a deny list, an offline proof and an audit step, all in the same change (the module check refuses
the rest).

## Two images, one list of sources

`silkeh/clang:21` carries Clang 21, CMake, clang-tidy, clang-format, the sanitizer and libFuzzer runtimes; the official
`gcc:15` image carries GCC 15 and no CMake. The GCC leg compiles the same `cmake/sources.txt` with the same
`cmake/warnings*.txt`, so the second compiler adds its own diagnostics without a second build description. Neither image
ships Ninja; presets use Unix Makefiles. Reversal: an image with both compilers and Ninja, digest-pinned.

## Why the architecture rule reads the compiler, not the source

A grep for `<chrono>` misses a header that includes it for you. `-H` prints the real include tree, so the rule looks at what
each core file itself includes; `nm` on the object shows what the code imports whatever the spelling. What stays out of reach
is listed in `gates/arch-check.py`.
