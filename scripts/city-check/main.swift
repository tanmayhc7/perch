// Checks for the city search (Sources/Perch/CityList.swift): run with scripts/check-cities.sh.
import Foundation

var failures = 0
func expect(_ typed: String, _ firstName: String?) {
    let r = CityList.search(typed, limit: 4)
    let ok = firstName == nil ? r.isEmpty : r.first?.name == firstName
    if !ok { failures += 1 }
    print("\(ok ? "PASS" : "FAIL") \"\(typed)\" -> \(r.map(\.name).joined(separator: ", "))")
}

// Typos and spellings that open-meteo.com's own search could not place
expect("Mumbay", "Mumbai"); expect("Londn", "London"); expect("New yrok", "New York"); expect("Bangalor", "Bengaluru")
expect("banglore", "Bengaluru"); expect("dehli", "Delhi"); expect("Hyderbad", "Hyderabad"); expect("kolkatta", "Kolkata")
expect("chenai", "Chennai"); expect("ahmedbad", "Ahmedabad"); expect("Pairs", "Paris"); expect("Tokio", "Tokyo")
expect("San Fransisco", "San Francisco")
// Old and alternative names, accents, partial typing
expect("Bombay", "Mumbai"); expect("nyc", "New York"); expect("münchen", "Munich"); expect("sao pau", "São Paulo")
expect("Pun", "Pune"); expect("pune", "Pune"); expect("san fran", "San Francisco")
// A direct match hides the near misses; nothing for gibberish or too little text
expect("zzzzqq", nil); expect("x", nil); expect("", nil)
let pune = CityList.search("pune", limit: 6)
if pune.count != 1 { failures += 1; print("FAIL \"pune\" should list only Pune, not typo guesses: \(pune.map(\.name))") }

// The list itself
let keys = CityList.entries.map { CityList.normalize($0.name) + "|" + $0.countryCode }
if Set(keys).count != keys.count { failures += 1; print("FAIL duplicate cities in the list") }
if CityList.entries.contains(where: { CityList.normalize($0.name).isEmpty }) { failures += 1; print("FAIL a city with an empty name") }
if CityList.entries.count < 400 { failures += 1; print("FAIL the list has only \(CityList.entries.count) cities") }

print(failures == 0 ? "✓ city search checks passed (\(CityList.entries.count) cities)" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
