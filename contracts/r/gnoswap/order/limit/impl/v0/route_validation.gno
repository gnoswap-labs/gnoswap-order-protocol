package impl

import (
	"strconv"
	"strings"

	ufmt "gno.land/p/nt/ufmt/v0"
)

// Copied from gnoswap-labs/gnoswap e139ad3b4c8676a76f6f97ecbb5aef36e5eabca0,
// contract/r/gnoswap/router/v1/utils.gno. Keep path-validation behavior aligned
// with Router; pool existence, hop limits and allocations are checked by Router.
const (
	POOL_SEPARATOR            = "*POOL*"
	errInvalidPoolPath        = "[GNOSWAP-ROUTER-008] invalid pool path"
	errInvalidRoutePath       = "[GNOSWAP-ROUTER-013] invalid route path"
	errInvalidRouteFirstToken = "[GNOSWAP-ROUTER-014] invalid route first token"
	errInvalidRouteLastToken  = "[GNOSWAP-ROUTER-015] invalid route last token"
	errRouteHopDisconnected   = "[GNOSWAP-ROUTER-017] route hop disconnected"
)

func validateRoutePaths(routePathArrString, inputToken, outputToken string) error {
	routePaths := strings.Split(routePathArrString, ",")

	for _, routePath := range routePaths {
		if err := validateRoutePath(routePath, inputToken, outputToken); err != nil {
			return err
		}
	}

	return nil
}

func validateRoutePath(routePath, inputToken, outputToken string) error {
	// Extract first and last tokens from the routePath
	var (
		firstToken, lastToken string
		err                   error
	)

	// multi-hop routePath
	if strings.Contains(routePath, POOL_SEPARATOR) {
		pools := strings.Split(routePath, POOL_SEPARATOR)

		// Get first token from first pool
		firstPool := pools[0]
		firstToken, _, _, err = getDataForSinglePathWithError(firstPool)
		if err != nil {
			return err
		}

		// Validate hop-to-hop continuity: output token of hop N must equal input token of hop N+1
		err = validatePoolPathHopContinuity(pools)
		if err != nil {
			return err
		}

		// Get last token from last pool
		lastPool := pools[len(pools)-1]
		_, lastToken, _, err = getDataForSinglePathWithError(lastPool)
		if err != nil {
			return err
		}
	} else {
		// single-hop routePath
		firstToken, lastToken, _, err = getDataForSinglePathWithError(routePath)
		if err != nil {
			return err
		}
	}

	if firstToken == "" || lastToken == "" {
		return makeErrorWithDetails(errInvalidRoutePath, ufmt.Sprintf("firstToken: %s, lastToken: %s", firstToken, lastToken))
	}

	// Validate consistency
	if firstToken != inputToken {
		return makeErrorWithDetails(errInvalidRouteFirstToken, ufmt.Sprintf("firstToken: %s, inputToken: %s", firstToken, inputToken))
	}

	if lastToken != outputToken {
		return makeErrorWithDetails(errInvalidRouteLastToken, ufmt.Sprintf("lastToken: %s, outputToken: %s", lastToken, outputToken))
	}

	return nil
}

func validatePoolPathHopContinuity(routePoolPaths []string) error {
	if len(routePoolPaths) < 2 {
		return nil
	}

	_, previousOut, _, pErr := getDataForSinglePathWithError(routePoolPaths[0])
	if pErr != nil {
		return pErr
	}

	for i := 1; i < len(routePoolPaths); i++ {
		nextIn, nextOut, _, nErr := getDataForSinglePathWithError(routePoolPaths[i])
		if nErr != nil {
			return nErr
		}

		if previousOut != nextIn {
			return makeErrorWithDetails(
				errRouteHopDisconnected,
				ufmt.Sprintf("hop %d output(%s) != hop %d input(%s)", i-1, previousOut, i, nextIn),
			)
		}

		previousOut = nextOut
	}

	return nil
}

func getDataForSinglePathWithError(poolPath string) (string, string, uint32, error) {
	poolPathSplit := strings.Split(poolPath, ":")
	if len(poolPathSplit) != 3 {
		return "", "", 0, makeErrorWithDetails(
			errInvalidPoolPath,
			ufmt.Sprintf("len(poolPathSplit) != 3, poolPath: %s", poolPath),
		)
	}

	poolPathSplit[0] = strings.TrimSpace(poolPathSplit[0])
	poolPathSplit[1] = strings.TrimSpace(poolPathSplit[1])

	if poolPathSplit[0] == "" || poolPathSplit[1] == "" {
		return "", "", 0, makeErrorWithDetails(
			errInvalidPoolPath,
			ufmt.Sprintf("token addresses cannot be empty: %s", poolPath),
		)
	}

	f, err := strconv.Atoi(poolPathSplit[2])
	if err != nil {
		return "", "", 0, makeErrorWithDetails(
			errInvalidPoolPath,
			ufmt.Sprintf("invalid fee: %s", poolPathSplit[2]),
		)
	}

	return poolPathSplit[0], poolPathSplit[1], uint32(f), nil
}
