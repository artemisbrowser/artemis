// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// physical constants and the periodic table. A bare name sits under the search row; a question or a named property leads
nonisolated enum FactAnswer {
    /// `unit` holds the row's boxes, `;` between them
    private static let constants: [(names: String, value: String, unit: String)] = [
        ("speed of light|speed of light in a vacuum|speed of light in vacuum", "299,792,458 m/s", "Exact;299,792.458 km/s;670,616,629 mph"),
        ("planck constant|planck's constant|plancks constant", "6.62607015×10⁻³⁴ J·s", "Exact"),
        ("reduced planck constant|h bar|hbar|dirac constant", "1.054571817×10⁻³⁴ J·s", ""),
        ("avogadro constant|avogadro's number|avogadros number|avogadro number|avogadro's constant", "6.02214076×10²³ per mole", "Exact"),
        ("boltzmann constant|boltzmann's constant", "1.380649×10⁻²³ J/K", "Exact"),
        ("elementary charge|charge of an electron|electron charge|charge of a proton", "1.602176634×10⁻¹⁹ C", "Exact"),
        ("gravitational constant|newton's constant|universal gravitational constant|big g", "6.6743×10⁻¹¹ m³/(kg·s²)", ""),
        ("standard gravity|acceleration due to gravity|gravity on earth|earth's gravity|gravitational acceleration", "9.80665 m/s²", "Standard value;32.174 ft/s²"),
        ("gas constant|ideal gas constant|universal gas constant|molar gas constant", "8.314462618 J/(mol·K)", ""),
        ("electron mass|mass of an electron|mass of electron", "9.1093837×10⁻³¹ kg", ""),
        ("proton mass|mass of a proton|mass of proton", "1.67262192×10⁻²⁷ kg", ""),
        ("neutron mass|mass of a neutron|mass of neutron", "1.6749275×10⁻²⁷ kg", ""),
        ("atomic mass unit|dalton|unified atomic mass unit", "1.66053907×10⁻²⁷ kg", ""),
        ("vacuum permittivity|permittivity of free space|electric constant|epsilon naught|epsilon zero", "8.8541878×10⁻¹² F/m", ""),
        ("vacuum permeability|permeability of free space|magnetic constant|mu naught|mu zero", "1.25663706×10⁻⁶ N/A²", ""),
        ("stefan-boltzmann constant|stefan boltzmann constant", "5.670374419×10⁻⁸ W/(m²·K⁴)", ""),
        ("faraday constant|faraday's constant", "96,485.33212 C/mol", ""),
        ("rydberg constant", "10,973,731.568 per metre", ""),
        ("fine structure constant|fine-structure constant", "0.0072973526", "About 1/137.036"),
        ("speed of sound|speed of sound in air", "343 m/s", "In dry air at 20 °C;1,235 km/h;767 mph"),
        ("astronomical unit|distance to the sun|distance from earth to sun|distance from the earth to the sun", "149,597,870.7 km", "Astronomical unit;92,955,807 miles"),
        ("light year|light-year|lightyear", "9.4607×10¹² km", "Distance light covers in a Julian year;5.8786×10¹² miles"),
        ("parsec", "3.0857×10¹³ km", "3.2616 light years"),
        ("absolute zero", "−273.15 °C", "−459.67 °F;0 K"),
        ("golden ratio|phi", "1.6180339887", ""),
        ("euler's number|eulers number|euler number", "2.7182818285", ""),
        ("radius of the earth|earth radius|radius of earth|earth's radius", "6,371 km", "Mean radius;3,959 miles"),
        ("mass of the earth|earth mass|mass of earth|earth's mass", "5.972×10²⁴ kg", ""),
        ("mass of the sun|solar mass|sun mass|mass of sun", "1.989×10³⁰ kg", ""),
        ("distance to the moon|distance from earth to moon|distance from the earth to the moon", "384,400 km", "Average, centre to centre;238,855 miles"),
    ]
    private static let named: [String: (value: String, unit: String)] = Dictionary(
        constants.flatMap { row in row.names.split(separator: "|").map { (String($0), (row.value, row.unit)) } }, uniquingKeysWith: { a, _ in a })

    /// symbol, name and standard atomic weight in atomic number order; no weight where no isotope is stable
    private static let elements: [(symbol: String, name: String, mass: String)] =
        """
        H Hydrogen 1.008|He Helium 4.0026|Li Lithium 6.94|Be Beryllium 9.0122|B Boron 10.81|C Carbon 12.011|N Nitrogen 14.007|O Oxygen 15.999|\
        F Fluorine 18.998|Ne Neon 20.180|Na Sodium 22.990|Mg Magnesium 24.305|Al Aluminium 26.982|Si Silicon 28.085|P Phosphorus 30.974|S Sulfur 32.06|\
        Cl Chlorine 35.45|Ar Argon 39.95|K Potassium 39.098|Ca Calcium 40.078|Sc Scandium 44.956|Ti Titanium 47.867|V Vanadium 50.942|Cr Chromium 51.996|\
        Mn Manganese 54.938|Fe Iron 55.845|Co Cobalt 58.933|Ni Nickel 58.693|Cu Copper 63.546|Zn Zinc 65.38|Ga Gallium 69.723|Ge Germanium 72.630|\
        As Arsenic 74.922|Se Selenium 78.971|Br Bromine 79.904|Kr Krypton 83.798|Rb Rubidium 85.468|Sr Strontium 87.62|Y Yttrium 88.906|Zr Zirconium 91.224|\
        Nb Niobium 92.906|Mo Molybdenum 95.95|Tc Technetium -|Ru Ruthenium 101.07|Rh Rhodium 102.91|Pd Palladium 106.42|Ag Silver 107.87|Cd Cadmium 112.41|\
        In Indium 114.82|Sn Tin 118.71|Sb Antimony 121.76|Te Tellurium 127.60|I Iodine 126.90|Xe Xenon 131.29|Cs Caesium 132.91|Ba Barium 137.33|\
        La Lanthanum 138.91|Ce Cerium 140.12|Pr Praseodymium 140.91|Nd Neodymium 144.24|Pm Promethium -|Sm Samarium 150.36|Eu Europium 151.96|\
        Gd Gadolinium 157.25|Tb Terbium 158.93|Dy Dysprosium 162.50|Ho Holmium 164.93|Er Erbium 167.26|Tm Thulium 168.93|Yb Ytterbium 173.05|\
        Lu Lutetium 174.97|Hf Hafnium 178.49|Ta Tantalum 180.95|W Tungsten 183.84|Re Rhenium 186.21|Os Osmium 190.23|Ir Iridium 192.22|Pt Platinum 195.08|\
        Au Gold 196.97|Hg Mercury 200.59|Tl Thallium 204.38|Pb Lead 207.2|Bi Bismuth 208.98|Po Polonium -|At Astatine -|Rn Radon -|Fr Francium -|\
        Ra Radium -|Ac Actinium -|Th Thorium 232.04|Pa Protactinium 231.04|U Uranium 238.03|Np Neptunium -|Pu Plutonium -|Am Americium -|Cm Curium -|\
        Bk Berkelium -|Cf Californium -|Es Einsteinium -|Fm Fermium -|Md Mendelevium -|No Nobelium -|Lr Lawrencium -|Rf Rutherfordium -|Db Dubnium -|\
        Sg Seaborgium -|Bh Bohrium -|Hs Hassium -|Mt Meitnerium -|Ds Darmstadtium -|Rg Roentgenium -|Cn Copernicium -|Nh Nihonium -|Fl Flerovium -|\
        Mc Moscovium -|Lv Livermorium -|Ts Tennessine -|Og Oganesson -
        """.split(separator: "|").map { row in
            let fields = row.split(separator: " ")
            return (String(fields[0]), String(fields[1]), fields[2] == "-" ? "" : String(fields[2]))
        }
    private static let numbers: [String: Int] = {
        var found = Dictionary(uniqueKeysWithValues: elements.enumerated().map { ($1.name.lowercased(), $0 + 1) })
        for (other, name) in [("aluminum", "aluminium"), ("cesium", "caesium"), ("sulphur", "sulfur")] { found[other] = found[name] }
        return found
    }()
    private static let symbols = Dictionary(uniqueKeysWithValues: elements.enumerated().map { ($1.symbol.lowercased(), $0 + 1) })

    private enum Property { case number, mass, symbol, name }
    private static let frames: [(opener: String, closer: String, property: Property)] = [
        ("atomic number of ", " atomic number", .number), ("atomic mass of ", " atomic mass", .mass), ("atomic weight of ", " atomic weight", .mass),
        ("molar mass of ", " molar mass", .mass), ("chemical symbol for ", " chemical symbol", .symbol), ("chemical symbol of ", " element symbol", .symbol),
        ("symbol for ", " symbol on the periodic table", .symbol), ("symbol of ", " periodic table symbol", .symbol),
    ]

    private static let digits: [(name: String, whole: String, places: String)] = [
        ("pi", "3", "1415926535897932384626433832795028841971693993751058209749445923078164062862089986280348253421170679"),
        ("e", "2", "71828182845904523536028747135266249775724709369995"),
    ]
    nonisolated(unsafe) private static let places = /(?:first )?(\d+) (?:digits|decimal places|decimals|places|dp)/

    /// `pi to 20 digits`, `first 50 digits of pi`, `e to 30 decimal places`: cut, not rounded
    private static func expansion(_ text: String) -> Answer? {
        for constant in digits {
            let asked = text.hasPrefix(constant.name + " to ") ? text.dropFirst(constant.name.count + 4)
                : text.hasPrefix(constant.name + " ") ? text.dropFirst(constant.name.count + 1)
                : text.hasSuffix(" of " + constant.name) ? text.dropLast(constant.name.count + 4) : nil
            guard let asked, let match = asked.wholeMatch(of: places), let count = Int(match.1), 1...constant.places.count ~= count else { continue }
            let title = constant.whole + "." + constant.places.prefix(count)
            var answer = Answer(id: "maths", title: title, caption: "\(count) decimal places", art: .symbol("function"), action: .copy(title), leads: true)
            answer.parts = [Answer.Part(value: "\(count) decimal places")]
            return answer
        }
        return nil
    }

    static func answer(_ text: String) -> Answer? {
        if let found = expansion(text) { return found }
        var asked = text.trimmingCharacters(in: CharacterSet(charactersIn: "? "))
        let opener = ["what is ", "what's ", "whats ", "what are ", "how fast is ", "how far is ", "how big is "].first { asked.hasPrefix($0) }
        asked = String(asked.dropFirst(opener?.count ?? 0))
        for article in ["the value of ", "the ", "a ", "an "] where asked.hasPrefix(article) { asked = String(asked.dropFirst(article.count)) }
        func row(_ title: String, _ caption: String, art: String, leads: Bool, parts: [Answer.Part]) -> Answer {
            var answer = Answer(id: "facts", title: title, caption: caption, art: .symbol(art), action: .copy(title), leads: leads)
            answer.parts = parts
            return answer
        }
        // a lone word is as often a name or a place: `dalton`, `phi`, `parsec`
        if let constant = named[asked], opener != nil || asked.contains(" ") {
            let boxes = constant.unit.split(separator: ";").map { Answer.Part(value: String($0)) }
            return row(constant.value, boxes.first?.value ?? "", art: "function", leads: opener != nil, parts: boxes)
        }
        var found: (number: Int, property: Property, leads: Bool)?
        for frame in frames where found == nil {
            let name = asked.hasPrefix(frame.opener) ? asked.dropFirst(frame.opener.count) : asked.hasSuffix(frame.closer) ? asked.dropLast(frame.closer.count) : nil
            if let number = name.flatMap({ numbers[String($0)] }) { found = (number, frame.property, true) }
        }
        if found == nil, asked.hasSuffix(" element"), let number = numbers[String(asked.dropLast(8))] { found = (number, .name, opener != nil) }
        let leads = [
            ("element number ", false), ("atomic number ", false), ("element ", false), ("what element is ", true), ("which element is ", true),
            ("what element has atomic number ", true), ("which element has atomic number ", true),
        ]
        for (lead, isQuestion) in leads where found == nil && asked.hasPrefix(lead) {
            let rest = String(asked.dropFirst(lead.count))
            if let number = Int(rest) ?? (lead.contains("number") ? nil : symbols[rest]), number > 0, elements.indices.contains(number - 1) {
                found = (number, .name, isQuestion || opener != nil)
            }
        }
        guard let found else { return nil }
        let element = elements[found.number - 1]
        let american = ["US", "CA"].contains(Answer.locale.region?.identifier ?? "") ? ["Aluminium": "Aluminum", "Caesium": "Cesium"] : [:]
        let name = american[element.name] ?? element.name
        let facts = [
            (Property.name, "Element", name), (.number, "Atomic number", String(found.number)), (.symbol, "Symbol", element.symbol),
            (.mass, "Atomic mass", element.mass),
        ]
        guard let title = facts.first(where: { $0.0 == found.property })?.2, !title.isEmpty else { return nil }
        let others = facts.filter { $0.0 != found.property && !$0.2.isEmpty }
        return row(
            title, others.map { "\($0.1) \($0.2)" }.joined(separator: ", "), art: "atom", leads: found.leads,
            parts: others.map { Answer.Part(label: $0.1, value: $0.2) })
    }
}
