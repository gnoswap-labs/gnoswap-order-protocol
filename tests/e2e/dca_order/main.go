// Command dca-order-test runs the DCA order E2E suite: real gnodev chains,
// the order contracts, and the external gnoswap-order-service DCA keeper.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"

	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/scenarios"
)

func main() {
	log.SetFlags(log.LstdFlags | log.LUTC)
	if err := run(); err != nil {
		log.Print(err)
		os.Exit(1)
	}
}

func run() error {
	if len(os.Args) < 2 || os.Args[1] != "suite" {
		return errors.New("usage: dca-order-test suite [flags]")
	}
	_, source, _, _ := runtime.Caller(0)
	defaultRoot := filepath.Clean(filepath.Join(filepath.Dir(source), "../../.."))
	flags := flag.NewFlagSet("suite", flag.ContinueOnError)
	root := flags.String("root", defaultRoot, "contract repository root (with tmp/gno and tmp/bin/gnodev)")
	state := flags.String("state", "", "fresh state directory (default <root>/tmp/dca-order-e2e/<timestamp>)")
	keeper := flags.String("keeper", "", "dca-keeper binary built from gnoswap-order-service (default <root>/tmp/bin/dca-keeper)")
	scenario := flags.String("scenario", "all", "comma-separated scenarios: "+strings.Join(scenarios.Names(), ", ")+", or all")
	timeout := flags.Duration("timeout", 9*time.Minute, "suite deadline")
	if err := flags.Parse(os.Args[2:]); err != nil {
		return err
	}
	if flags.NArg() != 0 {
		return fmt.Errorf("unexpected arguments: %v", flags.Args())
	}
	absRoot, err := filepath.Abs(*root)
	if err != nil {
		return fmt.Errorf("resolve repository root: %w", err)
	}
	*root = absRoot
	if *state == "" {
		*state = filepath.Join(*root, "tmp", "dca-order-e2e", time.Now().UTC().Format("20060102T150405Z"))
	}
	if *keeper == "" {
		*keeper = filepath.Join(*root, "tmp", "bin", "dca-keeper")
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	log.Printf("DCA E2E state: %s", *state)
	summary, err := scenarios.RunSuite(ctx, *root, *state, *keeper, *scenario, *timeout)
	if summary.Cases != nil {
		for _, result := range summary.Cases {
			status := "PASS"
			if !result.Passed {
				status = "FAIL"
			}
			fmt.Printf("%s %-18s %s\n", status, result.Scenario, result.FinishedAt.Sub(result.StartedAt).Round(time.Second))
		}
	}
	return err
}
