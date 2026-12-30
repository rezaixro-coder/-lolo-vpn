package desktop

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"reflect"
	"testing"
)

func TestTrayCountryItems(t *testing.T) {
	got := trayCountryItems([]trayLocation{
		{Code: "REC", Name: "Recomended Location", Recommended: true, PingMS: 30},
		{Code: "de", Name: "Germany", PingMS: 45},
		{Code: "NL", Name: "Netherlands"},
		{Code: "DE", Name: "Germany again"},
		{Code: "at", Name: "Austria", PingMS: 120},
		{Code: "", Name: "nowhere"},
		{Code: "JP"},
	})
	want := []trayCountryItem{
		{"", "Recommended"},
		{"fastest", "Fastest"},
		{"AT", "Austria · 120 ms"},
		{"DE", "Germany · 45 ms"},
		{"JP", "JP"},
		{"NL", "Netherlands"},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("items = %v\nwant %v", got, want)
	}
}

func TestTrayCountryKey(t *testing.T) {
	for in, want := range map[string]string{
		"": "", " ": "", "REC": "", "recommended": "",
		"fastest": "fastest", "Fastest": "fastest",
		"de": "DE", " nl ": "NL",
	} {
		if got := trayCountryKey(in); got != want {
			t.Errorf("trayCountryKey(%q) = %q, want %q", in, got, want)
		}
	}
}

// fakeCountryAPI answers the two reads and records the choice.
type fakeCountryAPI struct {
	country string
	chosen  map[string]string
	fail    bool
}

func (f *fakeCountryAPI) Do(_ context.Context, method, path string, body, out any) error {
	if f.fail {
		return errors.New("down")
	}
	var reply string
	switch {
	case method == http.MethodGet && path == "/api/locations":
		reply = `{"locations":[{"code":"DE","name":"Germany","ping_ms":40},{"code":"FR","name":"France"}]}`
	case method == http.MethodGet && path == "/api/settings":
		reply = `{"config":{"proxy":{"country":"` + f.country + `"}}}`
	case method == http.MethodPost && path == "/api/location":
		f.chosen = body.(map[string]string)
		return nil
	default:
		return errors.New("unexpected " + method + " " + path)
	}
	return json.Unmarshal([]byte(reply), out)
}

func TestFetchAndChooseTrayCountry(t *testing.T) {
	api := &fakeCountryAPI{country: "de"}
	items, chosen, err := fetchTrayCountries(context.Background(), api)
	if err != nil {
		t.Fatal(err)
	}
	if chosen != "DE" || len(items) != 4 || items[2].Label != "France" || items[3].Label != "Germany · 40 ms" {
		t.Fatalf("items = %v, chosen %q", items, chosen)
	}
	if err := chooseTrayCountry(context.Background(), api, "fastest"); err != nil {
		t.Fatal(err)
	}
	if api.chosen["country"] != "fastest" {
		t.Fatalf("chosen = %v", api.chosen)
	}
	if _, _, err := fetchTrayCountries(context.Background(), &fakeCountryAPI{fail: true}); err == nil {
		t.Fatal("a failed read must say so")
	}
}
