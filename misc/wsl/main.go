package main

import (
	"bytes"
	"cmp"
	"flag"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bombsimon/wsl/v5"
	"golang.org/x/tools/go/analysis"
)

func main() {
	fix := flag.Bool("fix", false, "apply WSL whitespace fixes")
	flag.Parse()
	if flag.NArg() == 0 {
		fmt.Fprintln(os.Stderr, "usage: gno-wsl [-fix] <file-or-directory> ...")
		os.Exit(2)
	}

	failed := false
	for _, root := range flag.Args() {
		err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if entry.IsDir() || !strings.HasSuffix(path, ".gno") {
				return nil
			}

			if err := checkFile(path, *fix); err != nil {
				fmt.Fprintln(os.Stderr, err)
				failed = true
			}
			return nil
		})
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			failed = true
		}
	}
	if failed {
		os.Exit(1)
	}
}

func diagnostics(path string, source []byte) (*token.FileSet, []analysis.Diagnostic, error) {
	fset := token.NewFileSet()
	// WSL filters on .go filenames. Only the parser's virtual filename changes;
	// source bytes and offsets remain those of the original .gno file.
	file, err := parser.ParseFile(fset, path+".go", source, parser.ParseComments|parser.AllErrors)
	if err != nil {
		return nil, nil, fmt.Errorf("%s: %w", path, err)
	}

	config := wsl.NewConfig()
	config.IncludeGenerated = true
	// Gno imports and built-in types cannot be resolved by Go's type checker.
	// Do not pretend the type-dependent error check ran successfully.
	delete(config.Checks, wsl.CheckErr)
	analyzer := wsl.NewAnalyzer(config)
	var result []analysis.Diagnostic
	_, err = analyzer.Run(&analysis.Pass{
		Analyzer:  analyzer,
		Fset:      fset,
		Files:     []*ast.File{file},
		TypesInfo: &types.Info{},
		Report:    func(d analysis.Diagnostic) { result = append(result, d) },
	})
	slices.SortFunc(result, func(a, b analysis.Diagnostic) int { return cmp.Compare(a.Pos, b.Pos) })
	return fset, result, err
}

func checkFile(path string, fix bool) error {
	source, err := os.ReadFile(path)
	if err != nil {
		return err
	}

	// Re-analyze after fixes: separating one statement group can expose another.
	for {
		fset, issues, err := diagnostics(path, source)
		if err != nil {
			return err
		}
		if len(issues) == 0 {
			return nil
		}
		if !fix {
			for _, issue := range issues {
				pos := fset.Position(issue.Pos)
				fmt.Fprintf(os.Stderr, "%s:%d:%d: %s (wsl_v5)\n", path, pos.Line, pos.Column, issue.Message)
			}
			return fmt.Errorf("%s: whitespace check failed", path)
		}

		var edits []analysis.TextEdit
		for _, issue := range issues {
			if len(issue.SuggestedFixes) != 0 {
				edits = append(edits, issue.SuggestedFixes[0].TextEdits...)
			}
		}
		slices.SortFunc(edits, func(a, b analysis.TextEdit) int {
			return cmp.Or(cmp.Compare(b.Pos, a.Pos), cmp.Compare(b.End, a.End))
		})
		previous := len(source) + 1
		changed := false
		for _, edit := range edits {
			start := fset.Position(edit.Pos).Offset
			end := fset.Position(edit.End).Offset
			if end >= previous {
				continue // Overlapping fixes are handled on the next analysis pass.
			}
			if !bytes.Equal(source[start:end], edit.NewText) {
				source = slices.Replace(source, start, end, edit.NewText...)
				changed = true
			}
			previous = start
		}
		if !changed {
			return fmt.Errorf("%s: whitespace issues could not be fixed automatically", path)
		}
		info, err := os.Stat(path)
		if err != nil {
			return err
		}
		if err := os.WriteFile(path, source, info.Mode().Perm()); err != nil {
			return err
		}
	}
}
