import Foundation

/// A place the weather can be shown for: one of the built-in major cities, or a result from open-meteo.com's search.
struct CitySuggestion: Identifiable, Equatable {
    var name: String
    var countryCode: String
    /// A state or region, when the search gave one ("Goa", "California").
    var region: String?
    /// Known for search results; the built-in cities are resolved when picked.
    var latitude: Double?
    var longitude: Double?
    /// A near miss for what was typed (a letter off), not a direct match: other, better matches rank above it.
    var isGuess = false

    var id: String { "\(name.lowercased())|\(countryCode)|\(region ?? "")" }
    var country: String { Locale(identifier: "en").localizedString(forRegionCode: countryCode) ?? countryCode }
    var subtitle: String { [region, country].compactMap { $0 }.joined(separator: ", ") }
}

/// About 400 of the world's major cities, for suggestions that appear as you type and that forgive typos. Only the name
/// and country are kept: the coordinates are looked up when one is picked, so there is nothing here to go out of date.
/// Anything not in the list (a town, a district) is found through open-meteo.com's search instead.
enum CityList {
    struct Entry {
        let name: String
        let countryCode: String
        /// Other spellings and old names that should find it ("Bangalore", "Bombay").
        let aliases: [String]
        fileprivate let keys: [String]
    }

    /// Suggestions for what has been typed so far: names that start with it come first, then words and fragments inside a
    /// name, then near misses (a letter swapped, missing or extra). Nothing before two letters.
    static func search(_ text: String, limit: Int = 6) -> [CitySuggestion] {
        let q = normalize(text)
        guard q.count >= 2 else { return [] }
        var scored: [(score: Double, index: Int, entry: Entry)] = []
        for (i, e) in entries.enumerated() {
            if let s = e.keys.compactMap({ score(q, against: $0) }).min() { scored.append((s, i, e)) }
        }
        // Equal scores keep the list's order, which puts the bigger cities first.
        scored.sort { ($0.score, $0.index) < ($1.score, $1.index) }
        // With a direct match (the text starts, or appears, in a name) the typo guesses would only be noise.
        if let first = scored.first, first.score < 4 { scored = scored.filter { $0.score < 4 } }
        return scored.prefix(limit).map { CitySuggestion(name: $0.entry.name, countryCode: $0.entry.countryCode, isGuess: $0.score >= 4) }
    }

    /// Lower case, no accents, letters and digits only, single spaces: "São Paulo" and "sao-paulo" are the same.
    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
        var out = "", gap = false
        for ch in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) { if gap && !out.isEmpty { out.append(" ") }; out.unicodeScalars.append(ch); gap = false } else { gap = true }
        }
        return out
    }

    /// Lower is better; nil is no match.
    static func score(_ q: String, against n: String) -> Double? {
        if n == q { return 0 }
        if n.hasPrefix(q) { return 1 + Double(n.count - q.count) * 0.001 }
        if n.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return 2 }
        if n.contains(q) { return 3 }
        // Typos need a few letters to go on, and forgive more the longer the text is.
        guard q.count >= 3 else { return nil }
        let allowed = q.count <= 4 ? 1 : (q.count <= 7 ? 2 : 3)
        let a = Array(q), b = Array(n)
        // Compared with the whole name (a finished word) and with just as much of its start as has been typed (unfinished).
        var best = distance(a, b)
        for len in Set([max(1, a.count - 1), a.count, a.count + 1]) where len <= b.count {
            best = min(best, distance(a, Array(b[0..<len])))
        }
        return best <= allowed ? 4 + Double(best) : nil
    }

    /// Edit distance where swapping two neighbouring letters counts as one change ("yrok" to "york" is 1).
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }

    static let entries: [Entry] = raw.split(separator: "\n").compactMap { line in
        let f = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard f.count >= 2, !f[0].isEmpty, f[1].count == 2 else { return nil }
        let aliases = f.count > 2 ? f[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } : []
        return Entry(name: f[0], countryCode: f[1], aliases: aliases, keys: ([f[0]] + aliases).map(normalize))
    }

    // Name | country | other names. Bigger and better-known cities first (that is the order ties are broken in).
    private static let raw = """
    Mumbai|IN|Bombay
    Delhi|IN|New Delhi
    Bengaluru|IN|Bangalore
    Hyderabad|IN
    Chennai|IN|Madras
    Kolkata|IN|Calcutta
    Pune|IN|Poona
    Ahmedabad|IN
    Jaipur|IN
    Surat|IN
    Lucknow|IN
    Kanpur|IN
    Nagpur|IN
    Indore|IN
    Bhopal|IN
    Visakhapatnam|IN|Vizag
    Patna|IN
    Vadodara|IN|Baroda
    Ghaziabad|IN
    Ludhiana|IN
    Agra|IN
    Nashik|IN|Nasik
    Faridabad|IN
    Meerut|IN
    Rajkot|IN
    Varanasi|IN|Benares
    Srinagar|IN
    Aurangabad|IN
    Amritsar|IN
    Navi Mumbai|IN
    Prayagraj|IN|Allahabad
    Ranchi|IN
    Coimbatore|IN
    Jabalpur|IN
    Gwalior|IN
    Vijayawada|IN
    Jodhpur|IN
    Madurai|IN
    Raipur|IN
    Kota|IN
    Guwahati|IN
    Chandigarh|IN
    Thiruvananthapuram|IN|Trivandrum
    Mysuru|IN|Mysore
    Bhubaneswar|IN
    Kochi|IN|Cochin
    Dehradun|IN
    Mangaluru|IN|Mangalore
    Udaipur|IN
    Shimla|IN|Simla
    Panaji|IN|Panjim,Goa
    Margao|IN
    Gurugram|IN|Gurgaon
    Noida|IN
    Thane|IN
    Kozhikode|IN|Calicut
    Tiruchirappalli|IN|Trichy
    Jamshedpur|IN
    Puducherry|IN|Pondicherry
    Shanghai|CN
    Beijing|CN|Peking
    Guangzhou|CN|Canton
    Shenzhen|CN
    Chengdu|CN
    Tianjin|CN
    Wuhan|CN
    Chongqing|CN
    Nanjing|CN
    Hangzhou|CN
    Xi'an|CN|Xian
    Shenyang|CN
    Harbin|CN
    Qingdao|CN
    Dalian|CN
    Kunming|CN
    Zhengzhou|CN
    Suzhou|CN
    Hong Kong|HK
    Macau|MO|Macao
    Tokyo|JP
    Osaka|JP
    Yokohama|JP
    Nagoya|JP
    Sapporo|JP
    Kyoto|JP
    Fukuoka|JP
    Kobe|JP
    Hiroshima|JP
    Sendai|JP
    Naha|JP|Okinawa
    Seoul|KR
    Busan|KR|Pusan
    Incheon|KR
    Daegu|KR
    Jeju|KR
    Taipei|TW
    Kaohsiung|TW
    Bangkok|TH
    Chiang Mai|TH
    Phuket|TH
    Pattaya|TH
    Ho Chi Minh City|VN|Saigon
    Hanoi|VN
    Da Nang|VN|Danang
    Singapore|SG
    Kuala Lumpur|MY
    George Town|MY|Penang
    Johor Bahru|MY
    Jakarta|ID
    Surabaya|ID
    Bandung|ID
    Denpasar|ID|Bali
    Medan|ID
    Manila|PH
    Quezon City|PH
    Cebu City|PH|Cebu
    Davao|PH
    Phnom Penh|KH
    Siem Reap|KH
    Vientiane|LA
    Yangon|MM|Rangoon
    Mandalay|MM
    Dhaka|BD|Dacca
    Chittagong|BD|Chattogram
    Karachi|PK
    Lahore|PK
    Islamabad|PK
    Rawalpindi|PK
    Faisalabad|PK
    Peshawar|PK
    Colombo|LK
    Kandy|LK
    Kathmandu|NP
    Thimphu|BT
    Malé|MV|Male,Maldives
    Kabul|AF
    Tashkent|UZ
    Samarkand|UZ
    Almaty|KZ
    Astana|KZ|Nur-Sultan
    Bishkek|KG
    Dushanbe|TJ
    Ulaanbaatar|MN|Ulan Bator
    Tehran|IR
    Isfahan|IR
    Mashhad|IR
    Shiraz|IR
    Baghdad|IQ
    Erbil|IQ
    Basra|IQ
    Istanbul|TR|Constantinople
    Ankara|TR
    Izmir|TR|Smyrna
    Antalya|TR
    Bursa|TR
    Riyadh|SA
    Jeddah|SA|Jiddah
    Mecca|SA|Makkah
    Medina|SA|Madinah
    Dammam|SA
    Dubai|AE
    Abu Dhabi|AE
    Sharjah|AE
    Doha|QA
    Kuwait City|KW
    Manama|BH
    Muscat|OM
    Sanaa|YE|Sana'a
    Amman|JO
    Beirut|LB
    Damascus|SY
    Aleppo|SY
    Jerusalem|IL
    Tel Aviv|IL|Tel Aviv-Yafo
    Haifa|IL
    Baku|AZ
    Tbilisi|GE
    Yerevan|AM
    Cairo|EG
    Alexandria|EG
    Giza|EG
    Sharm El Sheikh|EG
    Luxor|EG
    Casablanca|MA
    Rabat|MA
    Marrakesh|MA|Marrakech
    Tangier|MA
    Algiers|DZ
    Oran|DZ
    Tunis|TN
    Tripoli|LY
    Khartoum|SD
    Lagos|NG
    Abuja|NG
    Kano|NG
    Ibadan|NG
    Port Harcourt|NG
    Accra|GH
    Kumasi|GH
    Abidjan|CI
    Dakar|SN
    Bamako|ML
    Conakry|GN
    Freetown|SL
    Monrovia|LR
    Ouagadougou|BF
    Niamey|NE
    Lomé|TG|Lome
    Cotonou|BJ
    Douala|CM
    Yaoundé|CM|Yaounde
    Kinshasa|CD
    Lubumbashi|CD
    Brazzaville|CG
    Luanda|AO
    Addis Ababa|ET
    Nairobi|KE
    Mombasa|KE
    Kampala|UG
    Kigali|RW
    Dar es Salaam|TZ
    Dodoma|TZ
    Zanzibar|TZ
    Mogadishu|SO
    Djibouti|DJ
    Asmara|ER
    Lusaka|ZM
    Harare|ZW
    Maputo|MZ
    Antananarivo|MG
    Windhoek|NA
    Gaborone|BW
    Johannesburg|ZA|Joburg
    Cape Town|ZA
    Durban|ZA
    Pretoria|ZA
    Port Elizabeth|ZA|Gqeberha
    Port Louis|MU
    London|GB
    Birmingham|GB
    Manchester|GB
    Glasgow|GB
    Liverpool|GB
    Edinburgh|GB
    Leeds|GB
    Bristol|GB
    Sheffield|GB
    Cardiff|GB
    Belfast|GB
    Dublin|IE
    Cork|IE
    Paris|FR
    Marseille|FR
    Lyon|FR
    Toulouse|FR
    Nice|FR
    Nantes|FR
    Strasbourg|FR
    Bordeaux|FR
    Lille|FR
    Berlin|DE
    Hamburg|DE
    Munich|DE|München
    Cologne|DE|Köln
    Frankfurt|DE|Frankfurt am Main
    Stuttgart|DE
    Düsseldorf|DE|Dusseldorf
    Dortmund|DE
    Leipzig|DE
    Dresden|DE
    Hanover|DE|Hannover
    Nuremberg|DE|Nürnberg
    Madrid|ES
    Barcelona|ES
    Valencia|ES
    Seville|ES|Sevilla
    Zaragoza|ES
    Málaga|ES|Malaga
    Bilbao|ES
    Palma|ES|Palma de Mallorca
    Las Palmas|ES|Las Palmas de Gran Canaria
    Lisbon|PT|Lisboa
    Porto|PT|Oporto
    Rome|IT|Roma
    Milan|IT|Milano
    Naples|IT|Napoli
    Turin|IT|Torino
    Florence|IT|Firenze
    Venice|IT|Venezia
    Bologna|IT
    Genoa|IT|Genova
    Palermo|IT
    Catania|IT
    Verona|IT
    Amsterdam|NL
    Rotterdam|NL
    The Hague|NL|Den Haag
    Utrecht|NL
    Eindhoven|NL
    Brussels|BE|Bruxelles
    Antwerp|BE|Antwerpen
    Ghent|BE|Gent
    Luxembourg|LU
    Zurich|CH|Zürich
    Geneva|CH|Genève
    Basel|CH
    Bern|CH|Berne
    Lausanne|CH
    Vienna|AT|Wien
    Salzburg|AT
    Graz|AT
    Innsbruck|AT
    Prague|CZ|Praha
    Brno|CZ
    Bratislava|SK
    Budapest|HU
    Warsaw|PL|Warszawa
    Kraków|PL|Krakow,Cracow
    Łódź|PL|Lodz
    Wrocław|PL|Wroclaw
    Poznań|PL|Poznan
    Gdańsk|PL|Gdansk
    Copenhagen|DK|København
    Aarhus|DK
    Stockholm|SE
    Gothenburg|SE|Göteborg
    Malmö|SE|Malmo
    Oslo|NO
    Bergen|NO
    Helsinki|FI
    Tampere|FI
    Reykjavík|IS|Reykjavik
    Tallinn|EE
    Riga|LV
    Vilnius|LT
    Kyiv|UA|Kiev
    Kharkiv|UA|Kharkov
    Odesa|UA|Odessa
    Lviv|UA|Lvov
    Minsk|BY
    Moscow|RU|Moskva
    Saint Petersburg|RU|St Petersburg,Leningrad
    Novosibirsk|RU
    Yekaterinburg|RU
    Kazan|RU
    Nizhny Novgorod|RU
    Vladivostok|RU
    Sochi|RU
    Bucharest|RO|București
    Cluj-Napoca|RO|Cluj
    Sofia|BG
    Belgrade|RS|Beograd
    Zagreb|HR
    Split|HR
    Ljubljana|SI
    Sarajevo|BA
    Skopje|MK
    Tirana|AL
    Podgorica|ME
    Pristina|XK|Priština
    Chișinău|MD|Chisinau
    Athens|GR|Athína
    Thessaloniki|GR
    Valletta|MT
    Nicosia|CY
    New York|US|New York City,NYC
    Los Angeles|US|LA
    Chicago|US
    Houston|US
    Phoenix|US
    Philadelphia|US
    San Antonio|US
    San Diego|US
    Dallas|US
    San Jose|US
    Austin|US
    Jacksonville|US
    San Francisco|US|SF
    Columbus|US
    Fort Worth|US
    Indianapolis|US
    Charlotte|US
    Seattle|US
    Denver|US
    Washington|US|Washington DC,Washington D.C.
    Boston|US
    El Paso|US
    Nashville|US
    Detroit|US
    Oklahoma City|US
    Portland|US
    Las Vegas|US
    Memphis|US
    Louisville|US
    Baltimore|US
    Milwaukee|US
    Albuquerque|US
    Tucson|US
    Fresno|US
    Sacramento|US
    Kansas City|US
    Atlanta|US
    Miami|US
    Raleigh|US
    Omaha|US
    Minneapolis|US
    Tampa|US
    New Orleans|US
    Cleveland|US
    Pittsburgh|US
    Cincinnati|US
    Orlando|US
    St. Louis|US|Saint Louis
    Salt Lake City|US
    Honolulu|US
    Anchorage|US
    Toronto|CA
    Montréal|CA|Montreal
    Vancouver|CA
    Calgary|CA
    Edmonton|CA
    Ottawa|CA
    Winnipeg|CA
    Québec|CA|Quebec City,Quebec
    Halifax|CA
    Victoria|CA
    Mexico City|MX|Ciudad de México,CDMX
    Guadalajara|MX
    Monterrey|MX
    Puebla|MX
    Tijuana|MX
    Cancún|MX|Cancun
    Mérida|MX|Merida
    León|MX|Leon
    Havana|CU|La Habana
    Santo Domingo|DO
    Port-au-Prince|HT
    Kingston|JM
    San Juan|PR
    Nassau|BS
    Panama City|PA|Ciudad de Panamá
    San José|CR|San Jose
    Guatemala City|GT
    San Salvador|SV
    Tegucigalpa|HN
    Managua|NI
    Bogotá|CO|Bogota
    Medellín|CO|Medellin
    Cali|CO
    Cartagena|CO
    Caracas|VE
    Quito|EC
    Guayaquil|EC
    Lima|PE
    Cusco|PE|Cuzco
    La Paz|BO
    Santa Cruz|BO|Santa Cruz de la Sierra
    São Paulo|BR|Sao Paulo
    Rio de Janeiro|BR|Rio
    Brasília|BR|Brasilia
    Salvador|BR
    Fortaleza|BR
    Belo Horizonte|BR
    Manaus|BR
    Curitiba|BR
    Recife|BR
    Porto Alegre|BR
    Belém|BR|Belem
    Buenos Aires|AR
    Córdoba|AR|Cordoba
    Rosario|AR
    Mendoza|AR
    Santiago|CL
    Valparaíso|CL|Valparaiso
    Montevideo|UY
    Asunción|PY|Asuncion
    Georgetown|GY
    Paramaribo|SR
    Sydney|AU
    Melbourne|AU
    Brisbane|AU
    Perth|AU
    Adelaide|AU
    Canberra|AU
    Gold Coast|AU
    Hobart|AU
    Darwin|AU
    Auckland|NZ
    Wellington|NZ
    Christchurch|NZ
    Queenstown|NZ
    Port Moresby|PG
    Suva|FJ
    Nouméa|NC|Noumea
    Papeete|PF
    """
}
