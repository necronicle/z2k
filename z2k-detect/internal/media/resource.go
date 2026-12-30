package media

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"html"
	"image/png"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

var mediaLink = regexp.MustCompile(`https://[a-zA-Z0-9.-]+/[^\s"'<>\\]{1,1000}`)
var ErrResource = errors.New("no public control resource")

// Use a public page fetched on this router. Only directly advertised URLs
// are usable. Do not store pages, signed links, or user session data.
func Discover(ctx context.Context, kind, family string, compareVideo bool) (string, error) {
	if kind == "video" {
		return discoverVideo(ctx, family, compareVideo)
	}
	source := map[string]string{"cdninstagram.com": "https://www.instagram.com/", "fbcdn.net": "https://www.facebook.com/instagram/"}[kind]
	if source == "" {
		return "", ErrResource
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, source, nil)
	if err != nil {
		return "", ErrResource
	}
	tr := &http.Transport{DisableKeepAlives: true, MaxResponseHeaderBytes: 32768}
	defer tr.CloseIdleConnections()
	res, err := tr.RoundTrip(req)
	if err != nil {
		return "", ErrResource
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return "", ErrResource
	}
	page, err := io.ReadAll(io.LimitReader(res.Body, 3<<20))
	if err != nil {
		return "", ErrResource
	}
	return resource(page, kind, compareVideo)
}

func resource(page []byte, kind string, compareVideo bool) (string, error) {
	if kind == "video" {
		loc := streamField.FindIndex(page)
		if loc == nil {
			return "", ErrResource
		}
		var streams videoStreams
		if json.NewDecoder(bytes.NewReader(page[loc[1]:])).Decode(&streams) != nil {
			return "", ErrResource
		}
		return streams.pick(compareVideo)
	}
	if kind != "cdninstagram.com" && kind != "fbcdn.net" {
		return "", ErrResource
	}
	page = bytes.ReplaceAll(page, []byte(`\/`), []byte("/"))
	page = bytes.ReplaceAll(page, []byte(`\u0026`), []byte("&"))
	var fallback string
	for _, match := range mediaLink.FindAll(page, 2048) {
		if len(match) > 1000 {
			continue
		}
		u, e := url.Parse(html.UnescapeString(string(match)))
		if e != nil || !strings.HasSuffix(u.Hostname(), "."+kind) || strings.Contains(u.Hostname(), "-netseer-ipaddr-assoc.") {
			continue
		}
		if strings.HasSuffix(u.Path, ".jpg") || (kind == "cdninstagram.com" && strings.HasSuffix(u.Path, ".webp")) {
			return u.String(), nil
		}
		if fallback == "" && (strings.HasSuffix(u.Path, ".webp") || strings.HasSuffix(u.Path, ".png")) {
			fallback = u.String()
		}
	}
	if fallback != "" {
		return fallback, nil
	}
	return "", ErrResource
}

func staticImage(b []byte) bool {
	if len(b) < 32 || len(b) > 262144 {
		return false
	}
	if string(b[:4]) == "RIFF" && string(b[8:12]) == "WEBP" {
		id := string(b[12:16])
		return (id == "VP8 " || id == "VP8L" || id == "VP8X") && uint64(binary.LittleEndian.Uint32(b[4:8]))+8 == uint64(len(b)) && uint64(binary.LittleEndian.Uint32(b[16:20]))+20 <= uint64(len(b))
	}
	c, e := png.DecodeConfig(bytes.NewReader(b))
	if e != nil || c.Width > 1024 || c.Height > 1024 {
		return false
	}
	_, e = png.Decode(bytes.NewReader(b))
	return e == nil
}
