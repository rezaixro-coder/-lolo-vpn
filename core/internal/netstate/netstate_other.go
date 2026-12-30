//go:build !windows && !linux && !darwin

package netstate

func connected() bool { return true }

func current() (string, bool) { return "", false }
