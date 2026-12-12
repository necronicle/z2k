package media

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
)

type playerTransport func(*http.Request) (*http.Response, error)

func (f playerTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestPlayerLink(t *testing.T) {
	const mediaURL = "https://rr1.googlevideo.com/videoplayback?itag=397"
	const playerJSON = `{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"aqz-KE-bpKQ"},"streamingData" : {"formats":[{"mimeType":"video/mp4","url":"https://rr1.googlevideo.com/videoplayback?itag=18"}],"adaptiveFormats":[{"itag":397,"mimeType":"video/mp4; codecs=av01","url":"` + mediaURL + `"}]}}`
	const watch = `"VISITOR_DATA":"test-guest","streamingData":{"serverAbrStreamingUrl":"https://rr1.googlevideo.com/videoplayback"}`
	for _, tt := range []struct {
		name, page, reply, want string
		requests                int
	}{
		{"direct", playerJSON, "", mediaURL, 1},
		{"anonymous", watch, playerJSON, mediaURL, 2},
		{"missing context", "<html>error</html>", playerJSON, "", 1},
		{"wrong video", watch, strings.Replace(playerJSON, videoID, "wrong", 1), "", 2},
		{"unavailable", watch, strings.Replace(playerJSON, "OK", "LOGIN_REQUIRED", 1), "", 2},
		{"redirect", watch, "redirect", "", 2},
		{"too large", watch, strings.Repeat(" ", 1<<20) + playerJSON, "", 2},
	} {
		t.Run(tt.name, func(t *testing.T) {
			calls := 0
			tr := playerTransport(func(r *http.Request) (*http.Response, error) {
				calls++
				if r.URL.Host != "www.youtube.com" || r.URL.Scheme != "https" || r.Header.Get("Cookie") != "" || r.Header.Get("Authorization") != "" {
					t.Fatal("unexpected request")
				}
				b := tt.page
				code := 200
				switch calls {
				case 1:
					if r.Method != "GET" || r.URL.Query().Get("v") != videoID || r.Header.Get("X-Goog-Visitor-Id") != "" {
						t.Fatal("unexpected watch request")
					}
				case 2:
					if r.Method != "POST" || r.URL.Path != "/youtubei/v1/player" || r.Header.Get("X-Goog-Visitor-Id") != "test-guest" {
						t.Fatal("unexpected player request")
					}
					raw, _ := io.ReadAll(r.Body)
					if !strings.Contains(string(raw), videoID) {
						t.Fatal("missing video ID")
					}
					b = tt.reply
					if b == "redirect" {
						code = 302
					}
				default:
					t.Fatal("unexpected extra request")
				}
				return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(b))}, nil
			})
			got, e := playerLink(context.Background(), tr)
			if calls != tt.requests || got != tt.want || (tt.want == "" && !errors.Is(e, ErrResource)) || (tt.want != "" && e != nil) {
				t.Fatalf("unexpected result, requests=%d error=%v", calls, e)
			}
		})
	}
}
func TestInvalidVideoLinks(t *testing.T) {
	for _, link := range []string{"https://a.googlevideo.com/videoplayback?expire=1", "https://a.googlevideo.com/videoplayback?expire=no", "https://x@a.googlevideo.com/videoplayback", "https://a.googlevideo.com:8080/videoplayback", "https://a.googlevideo.com/other", "http://a.googlevideo.com/videoplayback", "https://.googlevideo.com/videoplayback", "https://a.googlevideo.com/videoplayback#fragment"} {
		if _, e := (videoStreams{Formats: []videoFormat{{URL: link, MimeType: "video/mp4"}}}).pick(); !errors.Is(e, ErrResource) {
			t.Fatal("unexpected link accepted")
		}
	}
}
