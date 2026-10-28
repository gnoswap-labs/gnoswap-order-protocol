package main

import (
	"context"
	"encoding/json"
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

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"
	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/environment"
	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/scenarios"
)

func main() {
	log.SetFlags(log.LstdFlags | log.LUTC)
	if err := run(); err != nil {
		log.Print(err)
		os.Exit(1)
	}
}

func run() error {
	if len(os.Args) < 2 {
		return errors.New("usage: limit-order-test {prepare|node|setup|keeper|e2e|suite} [flags]")
	}
	_, source, _, _ := runtime.Caller(0)
	flags := flag.NewFlagSet(os.Args[1], flag.ContinueOnError)
	root := flags.String("root", filepath.Clean(filepath.Join(filepath.Dir(source), "../../..")), "contract repository root")
	state := flags.String("state", "", "isolated local state directory")
	remote := flags.String("remote", "http://127.0.0.1:26657", "local node RPC endpoint")
	home := flags.String("home", "", "isolated keeper keybase (default <state>/keys)")
	key := flags.String("key", "keeper", "local keeper key name")
	once := flags.Bool("once", false, "run one keeper pass")
	interval := flags.Duration("interval", 2*time.Second, "keeper polling interval")
	maxInput := flags.Uint64("max-input", 0, "maximum input per fill, zero means remaining input")
	listen := flags.String("listen", "127.0.0.1:26657", "local node RPC listen address")
	runs := flags.Int("runs", 1, "number of fresh-chain suite repetitions")
	scenario := flags.String("scenario", "conditional-book", strings.Join(scenarios.Names(), ", ")+", or all")
	if err := flags.Parse(os.Args[2:]); err != nil {
		return err
	}
	if flags.NArg() != 0 {
		return fmt.Errorf("unexpected arguments: %v", flags.Args())
	}
	if *state == "" {
		*state = filepath.Join(*root, "tmp", "limit-order-e2e")
	}
	if *home == "" {
		*home = filepath.Join(*state, "keys")
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	switch os.Args[1] {
	case "prepare":
		return environment.Prepare(*root, *state)
	case "node":
		cmd, err := environment.NodeCommand(*root, *state, *listen)
		if err != nil {
			return err
		}
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Start(); err != nil {
			return fmt.Errorf("start local node: %w", err)
		}
		finished := make(chan error, 1)
		go func() { finished <- cmd.Wait() }()
		select {
		case err := <-finished:
			return err
		case <-ctx.Done():
			if err := cmd.Process.Signal(syscall.SIGTERM); err != nil {
				return err
			}
			return <-finished
		}
	case "setup":
		transactions, err := environment.Setup(*remote, *root, *state)
		if err != nil {
			return err
		}
		return printJSON(transactions)
	case "keeper":
		if *interval <= 0 {
			return errors.New("keeper interval must be positive")
		}
		chain, err := chainclient.New(*remote, *home, *key)
		if err != nil {
			return err
		}
		defer chain.Close()
		if err := chain.CheckChain(); err != nil {
			return err
		}
		log.Printf("keeper started: chain=%s signer=%s", chainclient.ChainID, chain.Address)
		var ticks <-chan time.Time
		if !*once {
			ticks = time.Tick(*interval)
		}
		for {
			fills, err := keeperrun.RunOnce(chain, *maxInput)
			if err != nil {
				return err
			}
			if err := printJSON(fills); err != nil {
				return err
			}
			if *once {
				return nil
			}
			select {
			case <-ctx.Done():
				return nil
			case <-ticks:
			}
			if err := chain.CheckChain(); err != nil {
				return err
			}
		}
	case "e2e":
		report, err := scenarios.Run(ctx, *scenario, *remote, *state)
		if err != nil {
			return err
		}
		return printJSON(report)
	case "suite":
		report, err := scenarios.RunSuite(ctx, *root, *state, *runs, *scenario)
		if err != nil {
			return err
		}
		return printJSON(report)
	default:
		return fmt.Errorf("unknown limit-order command %q", os.Args[1])
	}
}

func printJSON(value any) error {
	encoder := json.NewEncoder(os.Stdout)
	encoder.SetIndent("", "  ")
	return encoder.Encode(value)
}
