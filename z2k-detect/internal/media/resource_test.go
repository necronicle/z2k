package media

import (
	"context"
	"crypto/tls"
	"net/http"
	"testing"
	"time"
)

func TestPublicResources(t *testing.T) {
	for _, tt := range []struct{ kind, page, want string }{
		{"video", `"streamingData":{"formats":[{"mimeType":"video/mp4","url":"https://rr1.googlevideo.com/videoplayback?x=1\u0026y=2"}]}`, "https://rr1.googlevideo.com/videoplayback?x=1&y=2"},
		{"video", `"streamingData":{"formats":[{"mimeType":"video/mp4","signatureCipher":"unavailable"}]}`, ""},
		{"video", `"streamingData":{"formats":[{"mimeType":"video/mp4","url":"https://a.googlevideo.com.example.org/videoplayback"}]}`, ""},
		{"fbcdn.net", `"https://foo-netseer-ipaddr-assoc.xz.fbcdn.net/file.jpg"`, ""},
		{"fbcdn.net", `"https:\/\/img.fbcdn.net\/file.jpg?x=3&amp;y=2"`, "https://img.fbcdn.net/file.jpg?x=3&y=2"},
		{"cdninstagram.com", `"https://a.cdninstagram.com/i.webp"`, "https://a.cdninstagram.com/i.webp"},
	} {
		got, _ := resource([]byte(tt.page), tt.kind, false)
		if got != tt.want {
			t.Errorf("%q: %q != %q", tt.kind, got, tt.want)
		}
	}
}
func TestVideoRange(t *testing.T) {
	r := &http.Response{StatusCode: 206, Header: make(http.Header)}
	r.Header.Set("Content-Type", "video/mp4")
	r.Header.Set("Content-Range", "bytes 0-65535/123456")
	b := make([]byte, 65536)
	copy(b[4:], "ftyp")
	if !content("video", r, b) || content("video", r, b[:300]) {
		t.Fatal("unexpected range validation")
	}
	r.StatusCode = 200
	if content("video", r, b) {
		t.Fatal("ignored range accepted")
	}
}
func TestSharedKey(t *testing.T) {
	s := Search{Count: 2, Budget: 1024, Groups: [][]Target{{{Kind: "instagram", Pool: "rkn_tcp"}, {Kind: "mobile", Pool: "rkn_tcp"}}}}
	s.Measure = func(ctx context.Context, item Target, n int, v uint16) Result {
		r := Result{Count: 2, Key: "instagram.com|4", TLS: tls.VersionName(v), Duration: time.Millisecond}
		if (item.Kind == "instagram") != (n == 1) {
			r.Error = "transport"
		}
		return r
	}
	if r := s.Run(context.Background()); r.Winner != 0 || r.Status != "no-confirmed-pair" {
		t.Fatal(r)
	}
}
