// Package progtest runs real Bismuth programs (tests/run, examples)
// through the frontend and checks that the optimizer preserves their
// interpreted output at every level. It lives in its own package so that
// package opt's tests do not depend on the frontend building.
package progtest
