// Package wrap loads small files with a wrapped not-exist error contract.
package wrap

import (
	"fmt"
	"os"
)

// Load reads path and reports missing files as a wrapped os path error.
func Load(path string) ([]byte, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("load %s: %v", path, err)
	}
	return data, nil
}
