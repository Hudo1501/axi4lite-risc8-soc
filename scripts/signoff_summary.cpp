// =============================================================================
// signoff_summary.cpp  -  one-page signoff summary of a P5 LibreLane run
// -----------------------------------------------------------------------------
// Build once:   g++ -std=c++17 -O2 -o scripts/signoff_summary scripts/signoff_summary.cpp
//               (or: make scripts/signoff_summary)
// Use:          ./scripts/signoff_summary                  (latest run in runs/)
//               ./scripts/signoff_summary runs/<run>       (a specific run)
//
// Reads runs/<run>/final/metrics.json. A chip goes to the factory only if it
// works at EVERY corner, so P5 judges setup and hold at all three process
// corners and prints one line per corner:
//   tt  typical transistors, 25 C,  1.80 V
//   ss  slow transistors,   100 C,  1.60 V   (setup is hardest here)
//   ff  fast transistors,   -40 C,  1.95 V   (hold is hardest here)
// Each corner name in metrics.json also carries an RC corner (nom/min/max
// wires); the worst value over those is used.
// The real clock-tree skew (source latency - target latency, read from the
// post-route skew reports) is printed for information: STA already includes
// it in every slack above.
// Standard library only (C++17). metrics.json is a flat {"key": value} object.
// =============================================================================
#include <cmath>
#include <cstdlib>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

namespace fs = std::filesystem;

namespace {

// Minimal reader for a flat JSON object: keys are strings, values are
// numbers, strings, true/false/null. Nested objects/arrays are kept as raw text.
std::map<std::string, std::string> read_flat_json(const std::string& path) {
    std::ifstream f(path);
    std::stringstream ss;
    ss << f.rdbuf();
    const std::string s = ss.str();
    std::map<std::string, std::string> out;
    size_t i = s.find('{');
    if (i == std::string::npos) return out;
    ++i;
    auto skip_ws = [&]() {
        while (i < s.size() && std::isspace(static_cast<unsigned char>(s[i]))) ++i;
    };
    auto read_string = [&]() {
        std::string r;
        ++i;  // opening quote
        while (i < s.size() && s[i] != '"') {
            if (s[i] == '\\' && i + 1 < s.size()) { r += s[i + 1]; i += 2; }
            else r += s[i++];
        }
        ++i;  // closing quote
        return r;
    };
    while (i < s.size()) {
        skip_ws();
        if (i >= s.size() || s[i] == '}') break;
        if (s[i] == ',') { ++i; continue; }
        if (s[i] != '"') { ++i; continue; }
        std::string key = read_string();
        skip_ws();
        if (i < s.size() && s[i] == ':') ++i;
        skip_ws();
        std::string val;
        if (i < s.size() && s[i] == '"') {
            val = read_string();
        } else if (i < s.size() && (s[i] == '{' || s[i] == '[')) {
            int depth = 0;
            size_t start = i;
            do {
                if (s[i] == '{' || s[i] == '[') ++depth;
                else if (s[i] == '}' || s[i] == ']') --depth;
                ++i;
            } while (i < s.size() && depth > 0);
            val = s.substr(start, i - start);
        } else {
            size_t start = i;
            while (i < s.size() && s[i] != ',' && s[i] != '}') ++i;
            val = s.substr(start, i - start);
            while (!val.empty() && std::isspace(static_cast<unsigned char>(val.back())))
                val.pop_back();
        }
        out[key] = val;
    }
    return out;
}

bool to_number(const std::string& v, double& d) {
    if (v.empty() || v == "null" || v == "true" || v == "false") return false;
    try {
        size_t pos = 0;
        d = std::stod(v, &pos);
        return pos == v.size();
    } catch (...) {
        return false;
    }
}

// Worst value of a metric over all corners whose name contains 'corner_tag'
// (e.g. "tt"). worst_is_min: true for slack/TNS, false for |skew|.
bool corner_worst(const std::map<std::string, std::string>& m, const std::string& key,
                  const std::string& corner_tag, bool worst_is_min, double& out) {
    const std::string prefix = key + "__corner:";
    bool found = false;
    for (const auto& [k, v] : m) {
        if (k.compare(0, prefix.size(), prefix) != 0) continue;
        if (k.find(corner_tag, prefix.size()) == std::string::npos) continue;
        double d;
        if (!to_number(v, d)) continue;
        if (!worst_is_min) d = std::fabs(d);
        if (!found || (worst_is_min ? d < out : d > out)) out = d;
        found = true;
    }
    return found;
}

// Real clock skew (|source latency - target latency|, without clock
// uncertainty) from <run>/NN-openroad-stapostpnr/<corner>/skew.max.rpt,
// worst over the corners whose name contains 'corner_tag'.
// Understands both report styles:
//   new:  "  0.51 source latency X"  /  " -0.46 target latency Y"
//   old:  a "Latency CRPR Skew" table whose last line ends with the skew
bool real_skew_from_reports(const fs::path& run, const std::string& corner_tag, double& out) {
    // pick the last post-route STA step (highest step number)
    fs::path sta_dir;
    int best_num = -1;
    if (!fs::is_directory(run)) return false;
    for (const auto& e : fs::directory_iterator(run)) {
        const std::string name = e.path().filename().string();
        if (!e.is_directory() || name.find("stapostpnr") == std::string::npos) continue;
        int num = std::atoi(name.c_str());
        if (num > best_num) { best_num = num; sta_dir = e.path(); }
    }
    if (sta_dir.empty()) return false;

    bool found = false;
    for (const auto& c : fs::directory_iterator(sta_dir)) {
        if (!c.is_directory()) continue;
        if (c.path().filename().string().find(corner_tag) == std::string::npos) continue;
        std::ifstream f(c.path() / "skew.max.rpt");
        if (!f) continue;
        std::string line;
        double src = 0, tgt = 0, table_skew = 0;
        bool have_src = false, have_tgt = false, have_table = false, in_table = false;
        while (std::getline(f, line)) {
            std::istringstream ls(line);
            double v;
            std::string w1, w2;
            const auto has = [&](const char* w) { return line.find(w) != std::string::npos; };
            if (has("source latency") && (ls >> v)) { src = v; have_src = true; }
            else if (has("target latency") && (ls >> v)) { tgt = v; have_tgt = true; }
            else if (has("Latency") && has("Skew")) in_table = true;
            else if (in_table) {
                double a, b, cval;
                std::istringstream ts(line);
                if (ts >> a >> b >> cval) { table_skew = cval; have_table = true; }
            }
        }
        double skew;
        if (have_src && have_tgt) skew = std::fabs(src + tgt);   // target is printed negative
        else if (have_table) skew = std::fabs(table_skew);
        else continue;
        if (!found || skew > out) out = skew;
        found = true;
    }
    return found;
}

fs::path latest_run() {
    if (!fs::is_directory("runs")) {
        std::cerr << "No runs/ folder found. Run the flow first.\n";
        std::exit(1);
    }
    fs::path best;
    fs::file_time_type best_t{};
    for (const auto& e : fs::directory_iterator("runs")) {
        if (!e.is_directory()) continue;
        auto t = fs::last_write_time(e);
        if (best.empty() || t > best_t) { best = e.path(); best_t = t; }
    }
    if (best.empty()) { std::cerr << "runs/ is empty. Run the flow first.\n"; std::exit(1); }
    return best;
}

struct Check {
    const char* label;
    const char* key;
    bool (*ok)(double);
    const char* target;
};

bool eq0(double v) { return v == 0; }

}  // namespace

int main(int argc, char** argv) {
    const fs::path run = (argc > 1) ? fs::path(argv[1]) : latest_run();
    const fs::path metrics = run / "final" / "metrics.json";
    if (!fs::is_regular_file(metrics)) {
        std::cerr << metrics.string() << " not found - did the flow finish?\n";
        return 1;
    }
    const auto m = read_flat_json(metrics.string());
    const std::string line(66, '-');
    bool all_ok = true;

    std::printf("\nSignoff summary for %s\n%s\n", run.string().c_str(), line.c_str());

    // ---------------- timing, one line per process corner ----------------
    struct Corner { const char* tag; const char* name; };
    const std::vector<Corner> corners = {
        {"tt", "tt  typical, 25 C, 1.80 V"},
        {"ss", "ss  slow,   100 C, 1.60 V"},
        {"ff", "ff  fast,   -40 C, 1.95 V"},
    };
    std::printf("%-27s %10s %10s %8s\n", "Timing (worst slack, ns)", "setup", "hold", "result");
    for (const auto& c : corners) {
        double s = 0, h = 0, stns = 0, htns = 0;
        const bool have = corner_worst(m, "timing__setup__ws", c.tag, true, s) &&
                          corner_worst(m, "timing__hold__ws",  c.tag, true, h);
        corner_worst(m, "timing__setup__tns", c.tag, true, stns);
        corner_worst(m, "timing__hold__tns",  c.tag, true, htns);
        if (!have) { std::printf("%-27s %10s %10s %8s\n", c.name, "n/a", "n/a", "?"); continue; }
        const bool ok = s >= 0 && h >= 0 && stns == 0 && htns == 0;
        all_ok = all_ok && ok;
        std::printf("%-27s %+10.3f %+10.3f %8s\n", c.name, s, h, ok ? "PASS" : "FAIL");
    }
    std::printf("%s\n", line.c_str());

    // ---------------- physical checks ----------------
    const std::vector<Check> checks = {
        {"Routing DRC errors",     "route__drc_errors",         eq0, "= 0"},
        {"Magic DRC errors",       "magic__drc_error__count",   eq0, "= 0"},
        {"KLayout DRC errors",     "klayout__drc_error__count", eq0, "= 0"},
        {"LVS errors",             "design__lvs_error__count",  eq0, "= 0"},
        {"Antenna violating nets", "antenna__violating__nets",  eq0, "= 0"},
        {"Max slew violations",    "design__max_slew_violation__count", eq0, "= 0"},
        {"Max cap violations",     "design__max_cap_violation__count",  eq0, "= 0"},
    };
    for (const auto& c : checks) {
        double v = 0;
        auto it = m.find(c.key);
        if (it == m.end() || !to_number(it->second, v)) {
            std::printf("%-27s %10s   target %-6s ?\n", c.label, "n/a", c.target);
            continue;
        }
        const bool ok = c.ok(v);
        all_ok = all_ok && ok;
        std::printf("%-27s %10.0f   target %-6s %s\n", c.label, v, c.target, ok ? "PASS" : "FAIL");
    }
    std::printf("%s\n", line.c_str());

    // ---------------- for information ----------------
    for (const auto& c : corners) {
        double sk = 0;
        if (real_skew_from_reports(run, c.tag, sk))
            std::printf("Clock skew, real, %-9s %10.3f ns\n", c.tag, sk);
    }
    const std::vector<std::pair<const char*, const char*>> info = {
        {"Instances",        "design__instance__count"},
        {"Core area (um^2)", "design__core__area"},
        {"Utilization",      "design__instance__utilization"},
        {"Die box (um)",     "design__die__bbox"},
        {"Power, total (W)", "power__total"},
    };
    for (const auto& [label, key] : info) {
        auto it = m.find(key);
        std::printf("%-27s %s\n", label, it == m.end() ? "n/a" : it->second.c_str());
    }
    std::printf("%s\n", line.c_str());
    std::printf("P5 SIGNOFF: %s\n", all_ok ? "ALL CORNERS CLEAN - ready for tapeout"
                                           : "NOT CLEAN - fix the FAIL lines");

    const fs::path gds_dir = run / "final" / "gds";
    if (fs::is_directory(gds_dir)) {
        for (const auto& e : fs::directory_iterator(gds_dir)) {
            if (e.path().extension() == ".gds") {
                std::printf("GDSII: %s\n", e.path().string().c_str());
                break;
            }
        }
    }
    return all_ok ? 0 : 2;
}
