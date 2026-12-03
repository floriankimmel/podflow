package targets_test

import (
	"net/http"
	"net/http/httptest"

	"github.com/floriankimmel/podflow/internal/targets"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
)

var _ = Describe("Calling an http endpoint", func() {
	It("will lead to a successful response", func() {
		mux := http.NewServeMux()

		mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
			_, err := w.Write([]byte(`{}`))

			if err != nil {
				w.WriteHeader(500)
			}
		})

		testServer := httptest.NewServer(mux)

		defer testServer.Close()

		headers := map[string]string{
			"Content-Type": "application/json",
		}
		response, err := targets.SendHTTPRequest(targets.HTTPRequest{
			Method:  "POST",
			URL:     testServer.URL,
			Headers: headers,
			Body:    nil,
		})

		Expect(err).Should(BeNil())
		Expect(response.Status).Should(Equal(200))

	})

})
