package model

import (
	"encoding/json"
	"errors"
	"sync"
	"time"

	"github.com/dlclark/regexp2"
	"github.com/santhosh-tekuri/jsonschema/v6"
)

type localSchemaLoader struct{}

func (localSchemaLoader) Load(string) (any, error) {
	return nil, errors.New("Chief schemas cannot load external resources")
}

// NewJSONSchemaValidator compiles one trusted local schema on first use.
// Callers can reuse the validator for every value governed by that schema.
func NewJSONSchemaValidator(schema json.RawMessage) func(json.RawMessage) error {
	var once sync.Once
	var compiled *jsonschema.Schema
	var compileErr error
	return func(jsonValue json.RawMessage) error {
		once.Do(func() {
			definition, err := Decode(schema)
			if err != nil {
				compileErr = err
				return
			}
			compiled, compileErr = compileLocalSchema(definition)
		})
		if compileErr != nil {
			return compileErr
		}
		value, err := Decode(jsonValue)
		if err != nil {
			return err
		}
		return compiled.Validate(value)
	}
}

func compileLocalSchema(definition any) (*jsonschema.Schema, error) {
	compiler := jsonschema.NewCompiler()
	compiler.DefaultDraft(jsonschema.Draft7)
	compiler.UseLoader(localSchemaLoader{})
	compiler.UseRegexpEngine(compileSchemaRegexp)
	if err := compiler.AddResource("urn:chief:moku-tool", definition); err != nil {
		return nil, err
	}
	return compiler.Compile("urn:chief:moku-tool")
}

type schemaRegexp struct{ *regexp2.Regexp }

func (r schemaRegexp) MatchString(text string) bool {
	ok, err := r.Regexp.MatchString(text)
	return err == nil && ok
}
func compileSchemaRegexp(pattern string) (jsonschema.Regexp, error) {
	compiled, err := regexp2.Compile(pattern, regexp2.ECMAScript)
	if err != nil {
		return nil, err
	}
	compiled.MatchTimeout = time.Second
	return schemaRegexp{compiled}, nil
}
