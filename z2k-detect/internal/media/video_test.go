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
			got, e := playerLink(context.Background(), tr, false)
			if calls != tt.requests || got != tt.want || (tt.want == "" && !errors.Is(e, ErrResource)) || (tt.want != "" && e != nil) {
				t.Fatalf("unexpected result, requests=%d error=%v", calls, e)
			}
		})
	}
}
func TestInvalidVideoLinks(t *testing.T) {
	for _, link := range []string{"https://a.googlevideo.com/videoplayback?expire=1", "https://a.googlevideo.com/videoplayback?expire=no", "https://x@a.googlevideo.com/videoplayback", "https://a.googlevideo.com:8080/videoplayback", "https://a.googlevideo.com/other", "http://a.googlevideo.com/videoplayback", "https://.googlevideo.com/videoplayback", "https://a.googlevideo.com/videoplayback#fragment"} {
		if _, e := (videoStreams{Formats: []videoFormat{{URL: link, MimeType: "video/mp4"}}}).pick(false); !errors.Is(e, ErrResource) {
			t.Fatal("unexpected link accepted")
		}
	}
}

// A paced 480p rendition delivered only 3.3 MB within the 40s trial.
// The final comparison needs a stream with enough advertised throughput.
func TestComparisonChoosesHigherRateVideo(t *testing.T) {
	page := []byte(`{"streamingData":{"adaptiveFormats":[
		{"itag":397,"mimeType":"video/mp4","averageBitrate":333100,"bitrate":636127,"url":"https://rr1.googlevideo.com/videoplayback?itag=397"},
		{"itag":315,"mimeType":"video/webm","averageBitrate":18517889,"bitrate":26529656,"url":"https://rr1.googlevideo.com/videoplayback?itag=315"},
		{"itag":401,"mimeType":"video/mp4","averageBitrate":8844395,"bitrate":28529656,"url":"https://rr1.googlevideo.com/videoplayback?itag=401"},
		{"mimeType":"video/mp4","averageBitrate":30000000,"url":"https://example.org/videoplayback"},
		{"mimeType":"audio/webm","averageBitrate":30000000,"url":"https://rr1.googlevideo.com/videoplayback?itag=251"}
	]}}`)
	short, err := resource(page, "video", false)
	if err != nil || short != "https://rr1.googlevideo.com/videoplayback?itag=397" {
		t.Errorf("changed short check: %v", err)
	}
	got, err := resource(page, "video", true)
	if err != nil || got != "https://rr1.googlevideo.com/videoplayback?itag=315" {
		t.Errorf("comparison used a low-rate or invalid resource: %v", err)
	}
}

func TestComparisonRateFallback(t *testing.T) {
	const low = "https://rr1.googlevideo.com/videoplayback?itag=397"
	const high = "https://rr1.googlevideo.com/videoplayback?itag=315"
	for _, tc := range []struct {
		name             string
		bitrate, average int64
		want             string
	}{
		{"missing rates", 0, 0, low},
		{"fallback", 8000000, 0, high},
		{"tie", 8000000, 8000000, low},
		{"invalid", -1, 0, low},
	} {
		t.Run(tc.name, func(t *testing.T) {
			streams := videoStreams{AdaptiveFormats: []videoFormat{
				{URL: high, MimeType: "video/webm", Bitrate: tc.bitrate},
				{URL: low, MimeType: "video/mp4", Itag: 397, AverageBitrate: tc.average},
			}}
			if got, err := streams.pick(true); err != nil || got != tc.want {
				t.Errorf("got %q, %v, want %q", got, err, tc.want)
			}
		})
	}
}
