/* Guards the parameter contract: an ID that has shipped must never disappear,
   the range or unit it shipped with must never move, and an option may not be
   renamed under a stored index.

   Automation saved in an AU is keyed by the parameter's address, and the AU
   wrapper derives that address from a hash of the parameter ID
   (juce_audio_plugin_client_AU_1.mm: AudioUnitParameterID paramHash =
   juceParamID.hashCode()). Renaming an ID therefore moves its address and
   orphans every automation lane pointing at it, silently. Adding a parameter is
   safe — it cannot shift the others — so this reports additions and fails only
   when a known ID is gone.

   A range is the same kind of contract. Hosts store the plain value, not a
   normalised one, so narrowing `deessThr` from -60..0 to -40..0 leaves every
   saved session asking for a value the parameter no longer has, and the host
   clamps it without saying anything; widening rescales what the same stored
   number means. The browser preset bridge reads these bounds too, so a range
   change also moves what a recalled preset sounds like. A unit is part of the
   same promise: a number that quietly stops being milliseconds is a different
   parameter to anything reading it.

   The manifest's row rule is Tools/param_manifest.py's, and it is repeated here in
   C++ rather than shared: a compiled guard cannot import a Python module, and the
   Python gates cannot call into a binary. Tools/test_param_rows.py is what makes
   the two one rule — it feeds both the same awkward manifest on every build. The
   one deliberate difference is below readManifest: a line that is neither a row nor
   blank or a comment fails this check, where the fold ignores it, because a guard
   must not certify a file whose count it cannot account for.

   Usage: param_ids <manifest>            check (exit 1 if the contract moved)
          param_ids <manifest> --update   rewrite the manifest (a deliberate break) */
#include "../Source/dsp/ChainParams.h"

#include <cstdio>
#include <fstream>
#include <map>
#include <set>
#include <string>
#include <vector>

namespace {

struct Entry {
    std::string id;
    std::string name;
    std::string min, max, unit;
    std::string choices; // labels a host shows, '|'-joined; empty if continuous
};

/* %.6g is the same rounding the manifest was written with, so an unchanged
   table compares equal to itself and only a real change shows up; nine digits
   would print 0.35f as 0.349999994 */
std::string format(float value) {
    char buf[32];
    std::snprintf(buf, sizeof buf, "%.6g", static_cast<double>(value));
    return buf;
}

std::string join(const std::vector<std::string>& labels) {
    std::string out;
    for (const auto& label : labels) {
        if (!out.empty()) out += '|';
        out += label;
    }
    return out;
}

std::vector<std::string> splitTabs(const std::string& line) {
    std::vector<std::string> fields;
    std::size_t start = 0;
    for (;;) {
        const auto tab = line.find('\t', start);
        if (tab == std::string::npos) {
            fields.push_back(line.substr(start));
            return fields;
        }
        fields.push_back(line.substr(start, tab - start));
        start = tab + 1;
    }
}

/* param_manifest.py's rule, in C++: a line is a row when it is not blank, its
   first non-blank character is not '#', and it splits on tabs into exactly six
   cells, each stripped of surrounding whitespace. The whitespace set is spelled
   out because Python's strip() and splitlines() cover a carriage return that
   std::getline leaves behind. */
bool isBlank(const std::string& line) {
    return line.find_first_not_of(" \t\r\v\f") == std::string::npos;
}

bool isComment(const std::string& line) {
    const auto first = line.find_first_not_of(" \t\r\v\f");
    return first != std::string::npos && line[first] == '#';
}

std::string trimmed(const std::string& cell) {
    const auto first = cell.find_first_not_of(" \t\r\v\f");
    if (first == std::string::npos) return {};
    const auto last = cell.find_last_not_of(" \t\r\v\f");
    return cell.substr(first, last - first + 1);
}

std::vector<Entry> readManifest(const std::string& path, bool& ok,
                                std::vector<std::string>& notRows) {
    std::vector<Entry> entries;
    std::ifstream in(path);
    ok = in.good();
    std::string line;
    std::size_t number = 0;
    while (std::getline(in, line)) {
        ++number;
        if (isBlank(line) || isComment(line)) continue;
        auto fields = splitTabs(line);
        for (auto& field : fields) field = trimmed(field);
        if (fields.size() != 6) {
            // the readers would silently drop this line, so the file they count is
            // not the file this guard is reading: name it rather than pass either
            notRows.push_back("line " + std::to_string(number) + " has "
                              + std::to_string(fields.size()) + " cells, not six");
            continue;
        }
        entries.push_back(Entry {fields[0], fields[1], fields[2], fields[3], fields[4], fields[5]});
    }
    return entries;
}

std::string rangeOf(const Entry& entry) {
    return entry.min + ".." + entry.max + (entry.unit.empty() ? "" : " " + entry.unit);
}

std::string rangeOf(const voxatl::ParamSpec& spec) {
    return format(spec.min) + ".." + format(spec.max) + (spec.unit.empty() ? "" : " " + spec.unit);
}

} // namespace

int main(int argc, char** argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: param_ids <manifest> [--update]\n");
        return 2;
    }

    const std::string manifestPath = argv[1];
    const bool update = argc > 2 && std::string(argv[2]) == "--update";
    const auto specs = voxatl::parameterSpecs();

    if (update) {
        std::ofstream out(manifestPath);
        if (!out.good()) {
            std::fprintf(stderr, "cannot write %s\n", manifestPath.c_str());
            return 2;
        }
        out << "# The parameter contract VoxAtl ships, in table order:\n"
               "#   id<TAB>host name<TAB>min<TAB>max<TAB>unit<TAB>options\n"
               "# An AU keys saved automation by a hash of the id, so an id may be\n"
               "# added but never renamed or removed. Hosts store plain values, so a\n"
               "# range or a unit may not move either without rescaling every saved\n"
               "# session. Run `param_ids <this file> --update` only when the break is\n"
               "# intended, and say so in the commit message.\n";
        for (const auto& spec : specs)
            out << spec.id << '\t' << spec.name << '\t' << format(spec.min) << '\t' << format(spec.max)
                << '\t' << spec.unit << '\t' << join(voxatl::displayChoices(spec)) << '\n';
        std::printf("wrote %zu parameters (id, name, min, max, unit, options) to %s\n", specs.size(),
                    manifestPath.c_str());
        return 0;
    }

    bool readable = false;
    std::vector<std::string> notRows;
    const auto known = readManifest(manifestPath, readable, notRows);
    if (!readable) {
        std::fprintf(stderr, "cannot read %s\n", manifestPath.c_str());
        return 2;
    }
    if (!notRows.empty()) {
        for (const auto& what : notRows)
            std::printf("NOT A ROW  %s: %s\n", manifestPath.c_str(), what.c_str());
        std::printf("\n%d line(s) of %s are neither rows nor blank lines or comments.\n"
                    "Tools/param_manifest.py ignores them, so the counts derived from this\n"
                    "file and this guard would describe different contracts: fix the line\n"
                    "or drop it.\n",
                    static_cast<int>(notRows.size()), manifestPath.c_str());
        return 1;
    }

    std::set<std::string> current;
    std::map<std::string, const voxatl::ParamSpec*> specById;
    for (const auto& spec : specs) {
        current.insert(spec.id);
        specById[spec.id] = &spec;
    }

    std::set<std::string> shipped;
    int gone = 0;
    for (const auto& entry : known) {
        shipped.insert(entry.id);
        if (current.count(entry.id) != 0) continue;
        if (gone++ == 0)
            std::printf("\nparameter IDs that shipped and are no longer in the table:\n");
        std::printf("  %-18s was '%s'\n", entry.id.c_str(), entry.name.c_str());
    }

    int added = 0;
    for (const auto& spec : specs) {
        if (shipped.count(spec.id) != 0) continue;
        if (added++ == 0)
            std::printf("\nnew parameter IDs (safe for automation; update the manifest to record them):\n");
        std::printf("  %-18s '%s'\n", spec.id.c_str(), spec.name.c_str());
    }

    int moved = 0;
    for (const auto& entry : known) {
        const auto found = specById.find(entry.id);
        if (found == specById.end()) continue; // already reported as gone
        const auto& spec = *found->second;
        if (format(spec.min) == entry.min && format(spec.max) == entry.max && spec.unit == entry.unit)
            continue;
        if (moved++ == 0)
            std::printf("\nrange or unit changed for parameters that have shipped:\n");
        std::printf("  %-18s %-16s -> %-16s\n", entry.id.c_str(), rangeOf(entry).c_str(),
                    rangeOf(spec).c_str());
    }

    int relabelled = 0;
    for (const auto& entry : known) {
        const auto found = specById.find(entry.id);
        if (found == specById.end()) continue; // already reported as gone
        const std::string labels = join(voxatl::displayChoices(*found->second));
        if (labels == entry.choices) continue;
        if (relabelled++ == 0)
            std::printf("\noption list changed for parameters that have shipped:\n");
        std::printf("  %-18s '%s' -> '%s'\n", entry.id.c_str(), entry.choices.c_str(),
                    labels.c_str());
    }

    if (gone > 0) {
        std::printf("\n%d parameter ID(s) disappeared. AU automation is keyed by a hash of the ID,\n"
                    "so a rename moves the address and orphans every saved lane for it. If the\n"
                    "break is intended, record it with:\n    param_ids %s --update\n",
                    gone, manifestPath.c_str());
        return 1;
    }

    if (relabelled > 0) {
        std::printf("\n%d parameter(s) renamed an option. A saved session, an automation lane\n"
                    "or a preset stores the index, so the same number now means a different\n"
                    "setting and the host shows no warning. If the break is intended, record it\n"
                    "with:\n    param_ids %s --update\n",
                    relabelled, manifestPath.c_str());
        return 1;
    }

    if (moved > 0) {
        std::printf("\n%d parameter(s) changed range or unit. Hosts store plain values, not\n"
                    "normalised ones, so every saved session and automation lane that points at\n"
                    "one of these now means a different sound — and a browser preset recalled\n"
                    "through the bridge changes with it. If the break is intended, record it with:\n"
                    "    param_ids %s --update\n",
                    moved, manifestPath.c_str());
        return 1;
    }

    std::printf("parameters: %zu shipped, %d new, none renamed, ranges and units unchanged\n",
                specs.size(), added);
    return 0;
}
