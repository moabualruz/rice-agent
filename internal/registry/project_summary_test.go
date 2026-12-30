package registry

import (
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestLeadingCommentSkipsLinesThatDoNotDescribe(t *testing.T) {
	const want = "engines: starts the browsers"
	for name, body := range map[string]string{
		"plain":      "#!/usr/bin/env bash\n# " + want + "\nset -e\n",
		"licence":    "#!/usr/bin/env bash\n# Copyright 2026 The Authors\n# SPDX-License-Identifier: Apache-2.0\n\n# " + want + "\n",
		"typescript": "// SPDX-License-Identifier: MIT\n// @ts-check\n// " + want + "\n",
		"lint":       "#!/bin/sh\n# shellcheck disable=SC2016\n# " + want + "\n",
	} {
		p := filepath.Join(t.TempDir(), name)
		if err := os.WriteFile(p, []byte(body), 0o700); err != nil {
			t.Fatal(err)
		}
		if got := leadingComment(p); got != want {
			t.Errorf("%s: %q", name, got)
		}
	}
	p := filepath.Join(t.TempDir(), "only")
	if err := os.WriteFile(p, []byte("#!/bin/sh\n# Copyright 2026 The Authors\necho\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	if got := leadingComment(p); got != "" {
		t.Errorf("a licence alone is no summary: %q", got)
	}
}

func TestTargetsAfterAVeryLongLineAreFound(t *testing.T) {
	root := t.TempDir()
	for _, name := range []string{"Makefile", "justfile"} {
		if err := os.WriteFile(filepath.Join(root, name), []byte("a:\n#"+strings.Repeat("x", 70000)+"\nb:\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	var made []string
	for _, d := range makeTargets(root) {
		made = append(made, d.Name)
	}
	if !slices.Equal(made, []string{"a", "b"}) {
		t.Errorf("make targets %q", made)
	}
	if got := parseJustfile(filepath.Join(root, "justfile")); len(got) != 2 {
		t.Errorf("just recipes %q", slices.Sorted(maps.Keys(got)))
	}
}
