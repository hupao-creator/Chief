//go:build !darwin || !cgo

package diagnostics

func emit(string)    {}
func emitWAL(string) {}

func isDevelopmentBundle(string) bool { return false }
