//go:build !linux

package domainroute

import (
	"context"
	"errors"
	"time"
)

func receivePackets(context.Context, func([]byte, time.Time) bool, func(error), *dnsCaptureStats) (func(), error) {
	return nil, errors.New("DNS capture requires Linux")
}
