package dca

import (
	"errors"
)

var (
	// ErrInvalidInput is returned when an argument is out of its domain.
	ErrInvalidInput = errors.New("invalid input")

	// ErrOverflow is returned when a result does not fit in int64.
	ErrOverflow = errors.New("int64 overflow")

	// ErrAccumulatorBackwards is returned when the settlement accumulator
	// is below the order's debt.
	ErrAccumulatorBackwards = errors.New("accumulator moved backwards")

	// ErrInvalidCursor is returned when a schedule cursor cannot be parsed.
	ErrInvalidCursor = errors.New("invalid cursor")
)
