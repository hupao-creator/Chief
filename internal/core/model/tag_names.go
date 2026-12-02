package model

import (
	"strings"

	"golang.org/x/text/cases"
	"golang.org/x/text/language"
	"golang.org/x/text/unicode/norm"
)

func CollapseTagWhitespace(value string) string {
	return strings.Join(strings.FieldsFunc(value, ECMAScriptWhitespace), " ")
}

// SemanticTagKey is for matching. Stored names and IDs retain their original spelling.
func SemanticTagKey(name string) string {
	return CollapseTagWhitespace(cases.Lower(language.Und).String(norm.NFKC.String(name)))
}
