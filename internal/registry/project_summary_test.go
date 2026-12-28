package registry

import (
	"os"
	"path/filepath"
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
