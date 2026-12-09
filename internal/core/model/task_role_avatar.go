package model

import (
	"errors"
	"regexp"
	"strings"
)

// TaskRoleAvatar is a portable indexed sprite. A period is the transparent pixel.
type TaskRoleAvatar struct {
	Palette []string `json:"palette"`
	Rows    []string `json:"rows"`
}

var roleColor = regexp.MustCompile(`^#[0-9a-fA-F]{6}$`)

func (a TaskRoleAvatar) Validate() error {
	if len(a.Palette) < 1 || len(a.Palette) > 16 || len(a.Rows) != 32 {
		return errors.New("expected a 32-pixel portrait and 1 to 16 colors")
	}
	for _, c := range a.Palette {
		if !roleColor.MatchString(c) {
			return errors.New("invalid portrait color")
		}
	}
	alphabet := "0123456789abcdef"[:len(a.Palette)]
	ink, transparent := false, false
	for _, row := range a.Rows {
		if len(row) != 32 {
			return errors.New("portrait rows must contain 32 pixels")
		}
		for i := 0; i < len(row); i++ {
			if row[i] == '.' {
				transparent = true
				continue
			}
			if strings.IndexByte(alphabet, row[i]) < 0 {
				return errors.New("portrait pixel outside its palette")
			}
			ink = true
		}
	}
	if !ink || !transparent {
		return errors.New("portrait needs a figure and a transparent background")
	}
	return nil
}
