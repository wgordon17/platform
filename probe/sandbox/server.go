// Runs commands sent to POST /process. Probe only: it has no authentication.
package main

import (
	"encoding/json"
	"log"
	"net/http"
	"os"
	"os/exec"
)

func main() {
	http.HandleFunc("GET /readyz", func(w http.ResponseWriter, _ *http.Request) { w.Write([]byte("ok")) })
	http.HandleFunc("POST /process", func(w http.ResponseWriter, r *http.Request) {
		var in struct{ Command []string }
		if json.NewDecoder(r.Body).Decode(&in) != nil || len(in.Command) == 0 {
			http.Error(w, "bad request", 400)
			return
		}
		out, err := exec.Command(in.Command[0], in.Command[1:]...).CombinedOutput()
		code := 0
		if e, ok := err.(*exec.ExitError); ok {
			code = e.ExitCode()
		} else if err != nil {
			code, out = -1, []byte(err.Error())
		}
		json.NewEncoder(w).Encode(map[string]any{"out": string(out), "code": code})
	})
	log.Fatal(http.ListenAndServe(":"+os.Getenv("PORT"), nil))
}
