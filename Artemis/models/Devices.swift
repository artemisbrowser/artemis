// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// device screens in CSS px as each maker's browser reports them, with the device pixel ratio.
/// generated data: one row per device, tab-separated name, brand, kind, year, width, height, ratio, newest, computed
nonisolated enum Devices {
    enum Kind: String, CaseIterable {
        case phone, foldable, tablet, watch, laptop, desktop

        var title: String { rawValue.capitalized }
        var symbol: String {
            switch self {
            case .phone, .foldable: "iphone"
            case .tablet: "ipad"
            case .watch: "applewatch"
            case .laptop: "laptopcomputer"
            case .desktop: "desktopcomputer"
            }
        }
    }

    struct Entry: Identifiable {
        let name: String, brand: String, kind: Kind, year: Int, size: CGSize, ratio: Double
        /// the newest of its brand and kind
        let isNewest: Bool
        /// the size is its screen over the density it ships at, no browser's published report
        let isComputed: Bool
        var id: String { name }
    }

    static let all: [Entry] = table.split(separator: "\n").compactMap { line in
        let cells = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard cells.count == 9, let kind = Kind(rawValue: cells[2]), let year = Int(cells[3]), let width = Double(cells[4]),
            let height = Double(cells[5]), let ratio = Double(cells[6])
        else { return nil }
        return Entry(
            name: cells[0], brand: cells[1], kind: kind, year: year, size: CGSize(width: width, height: height), ratio: ratio,
            isNewest: cells[7] == "1", isComputed: cells[8] == "1")
    }

    /// brands with the most devices first
    static let brands: [String] = Dictionary(grouping: all, by: \.brand).sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.map(\.key)
    static let years: [Int] = Set(all.map(\.year)).sorted(by: >)

    /// newest first; every word of `query` must be in the name or brand
    static func matching(_ query: String, brand: String? = nil, kind: Kind? = nil, year: Int? = nil) -> [Entry] {
        let words = query.lowercased().split(separator: " ")
        return all.filter { entry in
            guard brand.map({ entry.brand == $0 }) ?? true, kind.map({ entry.kind == $0 }) ?? true, year.map({ entry.year == $0 }) ?? true
            else { return false }
            let text = "\(entry.brand) \(entry.name)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        .sorted { $0.year > $1.year }
    }

    private static let table = #"""
iPhone Duo (unfolded)	Apple	foldable	2026	626	890	3	0	0
iPhone Duo	Apple	foldable	2026	466	678	3	0	0
iPhone 18 Pro Max	Apple	phone	2026	440	956	3	1	0
iPhone 18 Pro	Apple	phone	2026	402	874	3	0	0
Apple Watch Ultra 4 49mm	Apple	watch	2026	211	257	2	0	0
Apple Watch Series 12 46mm	Apple	watch	2026	208	248	2	0	0
Apple Watch Series 12 42mm	Apple	watch	2026	187	223	2	0	0
iPhone 17e	Apple	phone	2026	390	844	3	0	0
iPad Air 13" (2026)	Apple	tablet	2026	1024	1366	2	0	0
iPad Air 11" (2026)	Apple	tablet	2026	820	1180	2	0	0
iPad Pro 13" (2025)	Apple	tablet	2025	1032	1376	2	1	0
iPad Pro 11" (2025)	Apple	tablet	2025	834	1210	2	0	0
iPhone Air	Apple	phone	2025	420	912	3	0	0
iPhone 17 Pro Max	Apple	phone	2025	440	956	3	0	0
iPhone 17 Pro	Apple	phone	2025	402	874	3	0	0
iPhone 17	Apple	phone	2025	402	874	3	0	0
Apple Watch Ultra 3 49mm	Apple	watch	2025	211	257	2	0	0
Apple Watch Series 11 46mm	Apple	watch	2025	208	248	2	0	0
Apple Watch Series 11 42mm	Apple	watch	2025	187	223	2	0	0
Apple Watch SE 3 44mm	Apple	watch	2025	184	224	2	0	0
Apple Watch SE 3 40mm	Apple	watch	2025	162	197	2	0	0
iPad Air 13" (2025)	Apple	tablet	2025	1024	1366	2	0	0
iPad Air 11" (2025)	Apple	tablet	2025	820	1180	2	0	0
iPad (11th gen)	Apple	tablet	2025	820	1180	2	0	0
iPhone 16e	Apple	phone	2025	390	844	3	0	0
iPad mini (7th gen)	Apple	tablet	2024	744	1133	2	0	0
Apple Watch Series 10 46mm	Apple	watch	2024	208	248	2	0	0
Apple Watch Series 10 42mm	Apple	watch	2024	187	223	2	0	0
iPhone 16 Pro Max	Apple	phone	2024	440	956	3	0	0
iPhone 16 Pro	Apple	phone	2024	402	874	3	0	0
iPhone 16 Plus	Apple	phone	2024	430	932	3	0	0
iPhone 16	Apple	phone	2024	393	852	3	0	0
iPad Pro 13" (2024)	Apple	tablet	2024	1032	1376	2	0	0
iPad Pro 11" (2024)	Apple	tablet	2024	834	1210	2	0	0
iPad Air 13" (2024)	Apple	tablet	2024	1024	1366	2	0	0
iPad Air 11" (2024)	Apple	tablet	2024	820	1180	2	0	0
iPhone 15 Pro Max	Apple	phone	2023	430	932	3	0	0
iPhone 15 Pro	Apple	phone	2023	393	852	3	0	0
iPhone 15 Plus	Apple	phone	2023	430	932	3	0	0
iPhone 15	Apple	phone	2023	393	852	3	0	0
Apple Watch Ultra 2 49mm	Apple	watch	2023	205	251	2	0	0
Apple Watch Series 9 45mm	Apple	watch	2023	198	242	2	0	0
Apple Watch Series 9 41mm	Apple	watch	2023	176	215	2	0	0
iPad Pro 12.9" (2022)	Apple	tablet	2022	1024	1366	2	0	0
iPad Pro 11" (2022)	Apple	tablet	2022	834	1194	2	0	0
iPad (10th gen)	Apple	tablet	2022	820	1180	2	0	0
iPhone 14 Plus	Apple	phone	2022	428	926	3	0	0
Apple Watch Ultra 49mm	Apple	watch	2022	205	251	2	0	0
iPhone 14 Pro Max	Apple	phone	2022	430	932	3	0	0
iPhone 14 Pro	Apple	phone	2022	393	852	3	0	0
iPhone 14	Apple	phone	2022	390	844	3	0	0
Apple Watch Series 8 45mm	Apple	watch	2022	198	242	2	0	0
Apple Watch Series 8 41mm	Apple	watch	2022	176	215	2	0	0
Apple Watch SE 2 44mm	Apple	watch	2022	184	224	2	0	0
Apple Watch SE 2 40mm	Apple	watch	2022	162	197	2	0	0
iPhone SE (3rd gen)	Apple	phone	2022	375	667	2	0	0
iPad Air (5th gen)	Apple	tablet	2022	820	1180	2	0	0
Apple Watch Series 7 45mm	Apple	watch	2021	198	242	2	0	0
Apple Watch Series 7 41mm	Apple	watch	2021	176	215	2	0	0
iPad mini (6th gen)	Apple	tablet	2021	744	1133	2	0	0
iPhone 13	Apple	phone	2021	390	844	3	0	0
iPhone 13 mini	Apple	phone	2021	375	812	3	0	0
iPhone 13 Pro Max	Apple	phone	2021	428	926	3	0	0
iPhone 13 Pro	Apple	phone	2021	390	844	3	0	0
iPad (9th gen)	Apple	tablet	2021	810	1080	2	0	0
iPad Pro 12.9" (2021)	Apple	tablet	2021	1024	1366	2	0	0
iPad Pro 11" (2021)	Apple	tablet	2021	834	1194	2	0	0
iPad Air (4th gen)	Apple	tablet	2020	820	1180	2	0	0
iPhone 12	Apple	phone	2020	390	844	3	0	0
iPhone 12 mini	Apple	phone	2020	375	812	3	0	0
iPhone 12 Pro Max	Apple	phone	2020	428	926	3	0	0
iPhone 12 Pro	Apple	phone	2020	390	844	3	0	0
iPad (8th gen)	Apple	tablet	2020	810	1080	2	0	0
Apple Watch Series 6 44mm	Apple	watch	2020	184	224	2	0	0
Apple Watch Series 6 40mm	Apple	watch	2020	162	197	2	0	0
Apple Watch SE 44mm	Apple	watch	2020	184	224	2	0	0
Apple Watch SE 40mm	Apple	watch	2020	162	197	2	0	0
iPhone SE (2nd gen)	Apple	phone	2020	375	667	2	0	0
iPad Pro 12.9" (2020)	Apple	tablet	2020	1024	1366	2	0	0
iPad Pro 11" (2020)	Apple	tablet	2020	834	1194	2	0	0
iPad (7th gen)	Apple	tablet	2019	810	1080	2	0	0
iPhone 11 Pro Max	Apple	phone	2019	414	896	3	0	0
iPhone 11 Pro	Apple	phone	2019	375	812	3	0	0
iPhone 11	Apple	phone	2019	414	896	2	0	0
Apple Watch Series 5 44mm	Apple	watch	2019	184	224	2	0	0
Apple Watch Series 5 40mm	Apple	watch	2019	162	197	2	0	0
iPad mini (5th gen)	Apple	tablet	2019	768	1024	2	0	0
iPad Air (3rd gen)	Apple	tablet	2019	834	1112	2	0	0
iPad Pro 12.9" (2018)	Apple	tablet	2018	1024	1366	2	0	0
iPad Pro 11" (2018)	Apple	tablet	2018	834	1194	2	0	0
iPhone XR	Apple	phone	2018	414	896	2	0	0
iPhone XS Max	Apple	phone	2018	414	896	3	0	0
iPhone XS	Apple	phone	2018	375	812	3	0	0
Apple Watch Series 4 44mm	Apple	watch	2018	184	224	2	0	0
Apple Watch Series 4 40mm	Apple	watch	2018	162	197	2	0	0
iPad (6th gen)	Apple	tablet	2018	768	1024	2	0	0
iPhone X	Apple	phone	2017	375	812	3	0	0
iPhone 8 Plus	Apple	phone	2017	414	736	3	0	0
iPhone 8	Apple	phone	2017	375	667	2	0	0
Apple Watch Series 3 42mm	Apple	watch	2017	156	195	2	0	0
Apple Watch Series 3 38mm	Apple	watch	2017	136	170	2	0	0
iPad Pro 12.9" (2017)	Apple	tablet	2017	1024	1366	2	0	0
iPad Pro 10.5"	Apple	tablet	2017	834	1112	2	0	0
iPad (5th gen)	Apple	tablet	2017	768	1024	2	0	0
iPhone 7 Plus	Apple	phone	2016	414	736	3	0	0
iPhone 7	Apple	phone	2016	375	667	2	0	0
Apple Watch Series 2 42mm	Apple	watch	2016	156	195	2	0	0
Apple Watch Series 2 38mm	Apple	watch	2016	136	170	2	0	0
Apple Watch Series 1 42mm	Apple	watch	2016	156	195	2	0	0
Apple Watch Series 1 38mm	Apple	watch	2016	136	170	2	0	0
iPhone SE (1st gen)	Apple	phone	2016	320	568	2	0	0
iPad Pro 9.7"	Apple	tablet	2016	768	1024	2	0	0
iPad Pro 12.9" (2015)	Apple	tablet	2015	1024	1366	2	0	0
iPhone 6s Plus	Apple	phone	2015	414	736	3	0	0
iPhone 6s	Apple	phone	2015	375	667	2	0	0
iPad mini 4	Apple	tablet	2015	768	1024	2	0	0
Apple Watch (1st gen) 42mm	Apple	watch	2015	156	195	2	0	0
Apple Watch (1st gen) 38mm	Apple	watch	2015	136	170	2	0	0
iPad Air 2	Apple	tablet	2014	768	1024	2	0	0
iPad mini 3	Apple	tablet	2014	768	1024	2	0	0
iPhone 6 Plus	Apple	phone	2014	414	736	3	0	0
iPhone 6	Apple	phone	2014	375	667	2	0	0
iPad mini 2	Apple	tablet	2013	768	1024	2	0	0
iPad Air	Apple	tablet	2013	768	1024	2	0	0
iPhone 5c	Apple	phone	2013	320	568	2	0	0
iPhone 5s	Apple	phone	2013	320	568	2	0	0
iPad (4th gen)	Apple	tablet	2012	768	1024	2	0	0
iPad mini (1st gen)	Apple	tablet	2012	768	1024	1	0	0
iPhone 5	Apple	phone	2012	320	568	2	0	0
iPad (3rd gen)	Apple	tablet	2012	768	1024	2	0	0
iPad 2	Apple	tablet	2011	768	1024	1	0	0
iPad (1st gen)	Apple	tablet	2010	768	1024	1	0	0
MacBook Pro 16" PROLED XDR	Apple	laptop	2026	1736	1133	2	1	0
MacBook Pro 14" PROLED XDR	Apple	laptop	2026	1512	993	2	0	0
MacBook Neo	Apple	laptop	2026	1204	753	2	0	0
MacBook Air 13" (M2 and later)	Apple	laptop	2022	1280	832	2	0	0
MacBook Air 15"	Apple	laptop	2023	1440	932	2	0	0
MacBook Air 13" (2018)	Apple	laptop	2018	1280	800	2	0	0
MacBook Air 13" (2017)	Apple	laptop	2017	1440	900	1	0	0
MacBook Pro 14"	Apple	laptop	2021	1512	982	2	0	0
MacBook Pro 16"	Apple	laptop	2021	1728	1117	2	0	0
MacBook Pro 16" (2019)	Apple	laptop	2019	1536	960	2	0	0
MacBook Pro 15" (2016)	Apple	laptop	2016	1440	900	2	0	0
MacBook Pro 13" (2016)	Apple	laptop	2016	1280	800	2	0	0
iMac 24"	Apple	desktop	2021	2240	1260	2	0	0
iMac 27" Retina 5K	Apple	desktop	2014	2560	1440	2	0	0
iMac 21.5" Retina 4K	Apple	desktop	2015	2048	1152	2	0	0
Studio Display	Apple	desktop	2022	2560	1440	2	0	0
Galaxy S III	Samsung	phone	2012	360	640	2	0	0
Galaxy S5	Samsung	phone	2014	360	640	3	0	0
Galaxy S6	Samsung	phone	2015	360	640	4	0	0
Galaxy S6 edge	Samsung	phone	2015	360	640	4	0	0
Galaxy S7	Samsung	phone	2016	360	640	4	0	0
Galaxy S7 edge	Samsung	phone	2016	360	640	4	0	0
Galaxy S8	Samsung	phone	2017	360	740	4	0	0
Galaxy S8+	Samsung	phone	2017	360	740	4	0	0
Galaxy S9	Samsung	phone	2018	360	740	4	0	0
Galaxy S9+	Samsung	phone	2018	360	740	4	0	0
Galaxy S10	Samsung	phone	2019	360	760	4	0	0
Galaxy S10+	Samsung	phone	2019	412	869	3.5	0	0
Galaxy S10 Lite	Samsung	phone	2020	412	914	2.625	0	0
Galaxy S20	Samsung	phone	2020	360	800	4	0	0
Galaxy S20+	Samsung	phone	2020	384	854	3.75	0	0
Galaxy S20 Ultra	Samsung	phone	2020	412	915	3.5	0	0
Galaxy S20 FE	Samsung	phone	2020	412	914	2.625	0	0
Galaxy S21	Samsung	phone	2021	360	800	3	0	0
Galaxy S21+	Samsung	phone	2021	384	854	2.8125	0	0
Galaxy S21 Ultra	Samsung	phone	2021	384	854	3.75	0	0
Galaxy S22	Samsung	phone	2022	360	780	3	0	0
Galaxy S22+	Samsung	phone	2022	384	832	2.8125	0	0
Galaxy S22 Ultra	Samsung	phone	2022	384	824	3.75	0	0
Galaxy S23	Samsung	phone	2023	360	780	3	0	0
Galaxy S23+	Samsung	phone	2023	384	832	2.8125	0	0
Galaxy S23 Ultra	Samsung	phone	2023	384	824	3.75	0	0
Galaxy S24	Samsung	phone	2024	360	780	3	0	0
Galaxy S25	Samsung	phone	2025	360	780	3	0	0
Galaxy S25+	Samsung	phone	2025	412	891	3.5	0	0
Galaxy S25 Ultra	Samsung	phone	2025	412	891	3.5	0	0
Galaxy S25 Edge	Samsung	phone	2025	412	891	3.5	0	0
Galaxy S26	Samsung	phone	2026	360	780	3	0	0
Galaxy S26+	Samsung	phone	2026	412	891	3.5	0	0
Galaxy S26 Ultra	Samsung	phone	2026	412	891	3.5	1	0
Galaxy Note II	Samsung	phone	2012	360	640	2	0	0
Galaxy Note 3	Samsung	phone	2013	360	640	3	0	0
Galaxy Note 4	Samsung	phone	2014	360	640	4	0	0
Galaxy Note 5	Samsung	phone	2015	480	853	3	0	0
Galaxy Note 8	Samsung	phone	2017	360	740	4	0	0
Galaxy Note 9	Samsung	phone	2018	360	740	4	0	0
Galaxy Note10	Samsung	phone	2019	412	869	2.625	0	0
Galaxy Note10+	Samsung	phone	2019	412	869	3.5	0	0
Galaxy Note20	Samsung	phone	2020	412	915	2.625	0	0
Galaxy Note20 Ultra	Samsung	phone	2020	412	883	3.5	0	0
Galaxy A6s	Samsung	phone	2018	360	720	3	0	0
Galaxy A30	Samsung	phone	2019	412	892	2.625	0	0
Galaxy A50	Samsung	phone	2019	412	892	2.625	0	0
Galaxy A50s	Samsung	phone	2019	412	892	2.625	0	0
Galaxy A70s	Samsung	phone	2019	412	914	2.625	0	0
Galaxy A51	Samsung	phone	2019	412	915	2.625	0	0
Galaxy A71	Samsung	phone	2020	412	914	2.625	0	0
Galaxy A31	Samsung	phone	2020	412	915	2.625	0	0
Galaxy A12	Samsung	phone	2020	360	800	2	0	0
Galaxy A32	Samsung	phone	2021	412	915	2.625	0	0
Galaxy A54	Samsung	phone	2023	412	892	2.625	0	0
Galaxy A35	Samsung	phone	2024	412	892	2.625	0	0
Galaxy A55	Samsung	phone	2024	412	892	2.625	0	0
Galaxy A36	Samsung	phone	2025	412	918	2.625	0	0
Galaxy A17	Samsung	phone	2025	412	892	2.625	0	0
Galaxy J7 Pro	Samsung	phone	2017	360	640	3	0	0
Galaxy J7 Prime 2	Samsung	phone	2018	412	732	2.625	0	0
Galaxy J4	Samsung	phone	2018	360	640	2	0	0
Galaxy J6	Samsung	phone	2018	360	740	2	0	0
Galaxy J8	Samsung	phone	2018	360	740	2	0	0
Galaxy Fold	Samsung	foldable	2019	280	653	3	0	0
Galaxy Fold (unfolded)	Samsung	foldable	2019	768	1076	2	0	0
Galaxy Z Fold2 (unfolded)	Samsung	foldable	2020	884	1104	2	0	0
Galaxy Z Fold5	Samsung	foldable	2023	344	882	2.625	0	0
Galaxy Z Fold5 (unfolded)	Samsung	foldable	2023	690	829	2.625	0	0
Galaxy Z Fold6	Samsung	foldable	2024	412	968	2.625	0	0
Galaxy Z Fold6 (unfolded)	Samsung	foldable	2024	744	860	2.625	0	0
Galaxy Z Fold7 (unfolded)	Samsung	foldable	2025	984	1092	2	0	0
Galaxy Z Fold8	Samsung	foldable	2026	416	657	3	0	0
Galaxy Z Fold8 (unfolded)	Samsung	foldable	2026	816	616	3	1	0
Galaxy Z Flip (unfolded)	Samsung	foldable	2020	412	1004	2.625	0	0
Galaxy Z Flip3 (unfolded)	Samsung	foldable	2021	360	880	3	0	0
Galaxy Z Flip6 (unfolded)	Samsung	foldable	2024	393	960	2.75	0	0
Galaxy Z Flip7 (unfolded)	Samsung	foldable	2025	360	840	3	0	0
Galaxy Tab (8.9")	Samsung	tablet	2011	800	1280	1	0	0
Galaxy Tab 2 7.0	Samsung	tablet	2012	600	1024	1	0	0
Galaxy Tab 2 10.1	Samsung	tablet	2012	800	1280	1	0	0
Galaxy Tab 3 10.1	Samsung	tablet	2013	800	1280	1	0	0
Galaxy Tab S4	Samsung	tablet	2018	712	1138	2.25	0	0
Galaxy Tab S7	Samsung	tablet	2020	800	1280	2	0	0
Galaxy Tab Active5 Pro	Samsung	tablet	2026	800	1280	1.5	0	0
Galaxy Z Flip7 FE	Samsung	foldable	2025	360	880	3	0	1
Galaxy Z Flip8	Samsung	foldable	2026	360	840	3	0	1
Galaxy Z TriFold (unfolded)	Samsung	foldable	2025	1080	792	2	0	1
Galaxy S26 FE	Samsung	phone	2026	384	832	2.8125	0	1
Galaxy Tab S8	Samsung	tablet	2022	753	1205	2.125	0	1
Galaxy Tab S8+	Samsung	tablet	2022	825	1318	2.125	0	1
Galaxy Tab S8 Ultra	Samsung	tablet	2022	924	1480	2	0	1
Galaxy Tab S9	Samsung	tablet	2023	753	1205	2.125	0	1
Galaxy Tab S9+	Samsung	tablet	2023	825	1318	2.125	0	1
Galaxy Tab S9 Ultra	Samsung	tablet	2023	1056	1692	1.75	0	1
Galaxy Tab S9 FE	Samsung	tablet	2023	823	1317	1.75	0	1
Galaxy Tab S9 FE+	Samsung	tablet	2023	753	1205	2.125	0	1
Galaxy Tab S10+	Samsung	tablet	2024	876	1400	2	0	1
Galaxy Tab S10 Ultra	Samsung	tablet	2024	1056	1692	1.75	0	1
Galaxy Tab S10 FE	Samsung	tablet	2025	823	1317	1.75	0	1
Galaxy Tab S10 FE+	Samsung	tablet	2025	900	1440	2	0	1
Galaxy Tab S10 Lite	Samsung	tablet	2025	880	1408	1.5	0	1
Galaxy Tab S11	Samsung	tablet	2025	753	1205	2.125	0	1
Galaxy Tab S11 Ultra	Samsung	tablet	2025	1056	1692	1.75	1	1
Galaxy Watch4 40mm	Samsung	watch	2021	198	198	2	0	1
Galaxy Watch4 44mm	Samsung	watch	2021	212	212	2.125	0	1
Galaxy Watch4 Classic 42mm	Samsung	watch	2021	198	198	2	0	1
Galaxy Watch4 Classic 46mm	Samsung	watch	2021	212	212	2.125	0	1
Galaxy Watch5 40mm	Samsung	watch	2022	198	198	2	0	1
Galaxy Watch5 44mm	Samsung	watch	2022	212	212	2.125	0	1
Galaxy Watch5 Pro 45mm	Samsung	watch	2022	212	212	2.125	0	1
Galaxy Watch6 40mm	Samsung	watch	2023	204	204	2.125	0	1
Galaxy Watch6 44mm	Samsung	watch	2023	226	226	2.125	0	1
Galaxy Watch6 Classic 43mm	Samsung	watch	2023	204	204	2.125	0	1
Galaxy Watch6 Classic 47mm	Samsung	watch	2023	226	226	2.125	0	1
Galaxy Watch7 40mm	Samsung	watch	2024	204	204	2.125	0	1
Galaxy Watch7 44mm	Samsung	watch	2024	226	226	2.125	0	1
Galaxy Watch Ultra 47mm	Samsung	watch	2024	226	226	2.125	0	1
Galaxy Watch FE 40mm	Samsung	watch	2024	198	198	2	0	1
Galaxy Watch8 40mm	Samsung	watch	2025	207	207	2.125	0	1
Galaxy Watch8 44mm	Samsung	watch	2025	226	226	2.125	0	1
Galaxy Watch8 Classic 46mm	Samsung	watch	2025	207	207	2.125	0	1
Nexus 4	Google	phone	2012	384	640	2	0	0
Nexus 5	Google	phone	2013	360	640	3	0	0
Nexus 6	Google	phone	2014	412	732	3.5	0	0
Nexus 6P	Google	phone	2015	412	732	3.5	0	0
Pixel	Google	phone	2016	412	732	2.625	0	0
Pixel XL	Google	phone	2016	412	732	3.5	0	0
Pixel 2	Google	phone	2017	411	731	2.625	0	0
Pixel 2 XL	Google	phone	2017	412	823	3.5	0	0
Pixel 3	Google	phone	2018	393	786	2.75	0	0
Pixel 3 XL	Google	phone	2018	412	846	3.5	0	0
Pixel 3a	Google	phone	2019	393	808	2.75	0	0
Pixel 3a XL	Google	phone	2019	412	823	2.625	0	0
Pixel 4	Google	phone	2019	393	830	2.75	0	0
Pixel 4 XL	Google	phone	2019	412	869	3.5	0	0
Pixel 4a	Google	phone	2020	393	851	2.75	0	0
Pixel 5	Google	phone	2020	393	851	2.75	0	0
Pixel 6	Google	phone	2021	412	915	2.625	0	0
Pixel 6 Pro	Google	phone	2021	412	892	3.5	0	0
Pixel 6a	Google	phone	2022	412	915	2.625	0	0
Pixel 7	Google	phone	2022	412	915	2.625	0	0
Pixel 7 Pro	Google	phone	2022	412	892	3.5	0	0
Pixel 7a	Google	phone	2023	412	915	2.625	0	0
Pixel 8	Google	phone	2023	412	915	2.625	0	0
Pixel 8 Pro	Google	phone	2023	448	997	3	0	0
Pixel 8a	Google	phone	2024	412	915	2.625	0	0
Pixel 9	Google	phone	2024	412	924	2.625	0	0
Pixel 9 Pro	Google	phone	2024	427	952	3	0	0
Pixel 9 Pro XL	Google	phone	2024	448	997	3	0	0
Pixel 10	Google	phone	2025	412	924	2.625	0	0
Pixel 10 Pro	Google	phone	2025	427	952	3	0	1
Pixel 10 Pro XL	Google	phone	2025	448	997	3	0	1
Pixel 11 Pro	Google	phone	2026	427	952	3	0	1
Pixel 11 Pro XL	Google	phone	2026	448	997	3	1	0
Pixel 9 Pro Fold	Google	foldable	2024	412	922	2.625	0	0
Pixel 9 Pro Fold (unfolded)	Google	foldable	2024	836	842	2.625	0	0
Pixel 10 Pro Fold	Google	foldable	2025	412	901	2.625	0	0
Pixel 10 Pro Fold (unfolded)	Google	foldable	2025	692	717	3	0	0
Nexus 7 (2012)	Google	tablet	2012	604	966	1.325	0	0
Nexus 7 (2013)	Google	tablet	2013	600	960	2	0	0
Nexus 10	Google	tablet	2012	800	1280	2	0	0
Nexus 9	Google	tablet	2014	768	1024	2	0	0
Pixel Tablet	Google	tablet	2023	800	1280	2	0	1
Pixel 10a	Google	phone	2026	412	924	2.625	0	1
Pixel 11	Google	phone	2026	412	924	2.625	0	1
Pixel 11 Pro Fold (unfolded)	Google	foldable	2026	852	883	2.4375	0	1
Pixel Watch	Google	watch	2022	192	192	2	0	1
Pixel Watch 2	Google	watch	2023	192	192	2	0	1
Pixel Watch 3 41mm	Google	watch	2024	204	204	2	0	1
Pixel Watch 3 45mm	Google	watch	2024	228	228	2	0	1
Pixel Watch 4 41mm	Google	watch	2025	213	213	2	0	1
Pixel Watch 4 45mm	Google	watch	2025	240	240	2	0	1
Pixel Watch 5 41mm	Google	watch	2026	213	213	2	0	1
Pixel Watch 5 45mm	Google	watch	2026	240	240	2	0	1
OnePlus 5T	OnePlus	phone	2017	360	720	3	0	0
OnePlus 6	OnePlus	phone	2018	412	869	2.625	0	0
OnePlus 6T	OnePlus	phone	2018	412	892	2.625	0	0
OnePlus 7	OnePlus	phone	2019	412	892	2.625	0	0
OnePlus 7 Pro	OnePlus	phone	2019	412	892	3.5	0	0
OnePlus 7T	OnePlus	phone	2019	412	914	2.625	0	0
OnePlus 7T Pro	OnePlus	phone	2019	412	892	3.5	0	0
OnePlus 8	OnePlus	phone	2020	412	915	2.625	0	0
OnePlus 8 Pro	OnePlus	phone	2020	412	906	3.5	0	0
OnePlus 8T	OnePlus	phone	2020	412	914	2.625	0	0
OnePlus Nord	OnePlus	phone	2020	412	915	2.625	0	0
OnePlus Nord 2	OnePlus	phone	2021	412	915	2.625	0	0
OnePlus 9	OnePlus	phone	2021	412	915	2.625	0	0
OnePlus 9 Pro	OnePlus	phone	2021	412	919	3.5	0	0
OnePlus 12	OnePlus	phone	2023	412	905	3.5	0	0
OnePlus Nord 4	OnePlus	phone	2024	360	924	3	0	0
OnePlus 13	OnePlus	phone	2024	412	905	3.5	0	0
Mi 3	Xiaomi	phone	2013	360	640	3	0	0
Mi 4	Xiaomi	phone	2014	360	640	3	0	0
Mi 6	Xiaomi	phone	2017	393	816	2.75	0	0
Mi 8	Xiaomi	phone	2018	393	817	2.75	0	0
Mi 8 SE	Xiaomi	phone	2018	393	816	2.75	0	0
Mi 9	Xiaomi	phone	2019	393	851	2.75	0	0
Mi 9 SE	Xiaomi	phone	2019	393	851	2.75	0	0
Mi 9 Lite	Xiaomi	phone	2019	393	851	2.75	0	0
Mi 10	Xiaomi	phone	2020	393	851	2.75	0	0
Mi 10 Pro	Xiaomi	phone	2020	393	851	2.75	0	0
Mi 10T Pro	Xiaomi	phone	2020	393	873	2.75	0	0
Mi 11i	Xiaomi	phone	2021	360	800	3	0	0
Xiaomi 12	Xiaomi	phone	2021	360	800	3	0	0
Xiaomi 15 Pro	Xiaomi	phone	2024	412	914	3.5	0	0
Xiaomi 17	Xiaomi	phone	2025	406	885	3	0	0
Xiaomi 17 Ultra	Xiaomi	phone	2026	400	869	3	0	0
Xiaomi 17T	Xiaomi	phone	2026	423	919	3	0	0
Xiaomi 17T Pro	Xiaomi	phone	2026	427	924	3	0	0
Redmi Note 7	Xiaomi	phone	2019	393	851	2.75	0	0
Redmi Note 8	Xiaomi	phone	2019	393	851	2.75	0	0
Redmi Note 8 Pro	Xiaomi	phone	2019	393	851	2.75	0	0
Redmi Note 9	Xiaomi	phone	2020	393	851	2.75	0	0
Redmi Note 9 Pro	Xiaomi	phone	2020	393	873	2.75	0	0
Redmi Note 17	Xiaomi	phone	2026	393	871	2.75	0	0
Xiaomi 18 Pro	Xiaomi	phone	2026	374	812	3	0	1
Xiaomi 18 Pro Max	Xiaomi	phone	2026	403	875	3	1	1
P9	Huawei	phone	2016	360	640	3	0	0
P8 Lite (2017)	Huawei	phone	2017	360	640	3	0	0
P10 Plus	Huawei	phone	2017	360	640	4	0	0
Mate 10 Lite	Huawei	phone	2017	360	720	3	0	0
P20 Pro	Huawei	phone	2018	360	747	3	0	0
P20 lite	Huawei	phone	2018	360	760	3	0	0
Mate 20 Pro	Huawei	phone	2018	360	780	4	0	0
Mate 20 Lite	Huawei	phone	2018	360	780	3	0	0
P30	Huawei	phone	2019	360	780	3	0	0
P30 Pro	Huawei	phone	2019	360	780	3	0	0
P30 Lite	Huawei	phone	2019	360	771	3	0	0
Mate 30	Huawei	phone	2019	360	780	3	0	0
Mate 30 Pro	Huawei	phone	2019	392	800	3	0	0
Y9 Prime 2019	Huawei	phone	2019	360	780	3	0	0
Y9s	Huawei	phone	2019	360	780	3	0	0
nova 6	Huawei	phone	2019	360	800	3	0	0
P40	Huawei	phone	2020	360	780	3	0	0
P40 Pro	Huawei	phone	2020	400	880	3	0	0
P40 Lite	Huawei	phone	2020	360	770	3	0	0
nova 7 Pro	Huawei	phone	2020	360	780	3	0	0
nova 7 SE	Huawei	phone	2020	360	800	3	0	0
nova 7i	Huawei	phone	2020	360	770	3	0	0
Mate 70 Pro	Huawei	phone	2024	411	885	3.2	0	0
MatePad Pro	Huawei	tablet	2019	800	1280	2	0	0
Find X3 Pro	Oppo	phone	2021	360	804	4	0	0
Find X8 Pro	Oppo	phone	2024	395	869	3.2	0	0
vivo Y20	Vivo	phone	2020	385	854	1.875	0	0
vivo X200 Pro	Vivo	phone	2024	394	875	3.2	0	0
Honor 6X	Honor	phone	2016	360	640	3	0	0
Honor 7X	Honor	phone	2017	360	720	3	0	0
Honor 8X	Honor	phone	2018	360	780	3	0	0
Honor 9X	Honor	phone	2019	360	780	3	0	0
Honor Magic7 Pro	Honor	phone	2024	400	875	3.2	0	0
Honor 600 Pro	Honor	phone	2026	421	909	3	0	0
Moto G4	Motorola	phone	2016	360	640	3	0	0
Moto E5 Plus	Motorola	phone	2018	360	720	2	0	0
Moto G8	Motorola	phone	2020	360	780	2	0	0
Moto G87	Motorola	phone	2026	424	924	3	0	0
Xperia Z	Sony	phone	2013	360	640	3	0	0
Xperia Z Ultra	Sony	phone	2013	540	960	2	0	0
Xperia Z3	Sony	phone	2014	360	640	3	0	0
Xperia Z5	Sony	phone	2015	360	640	3	0	0
Xperia C4	Sony	phone	2015	540	960	2	0	0
Xperia X	Sony	phone	2016	360	640	3	0	0
Xperia XZ	Sony	phone	2016	360	640	3	0	0
Xperia 1	Sony	phone	2019	411	960	4	0	0
Xperia 5	Sony	phone	2019	360	840	3	0	0
Xperia 10	Sony	phone	2019	360	840	3	0	0
Xperia 10 Plus	Sony	phone	2019	360	840	3	0	0
Xperia L4	Sony	phone	2020	360	840	2	0	0
LG G3	LG	phone	2014	360	640	4	0	0
LG G4	LG	phone	2015	360	640	4	0	0
LG G5	LG	phone	2016	360	640	4	0	0
LG G6	LG	phone	2017	360	720	4	0	0
LG G8 ThinQ	LG	phone	2019	360	780	4	0	0
LG G8X ThinQ	LG	phone	2019	360	780	3	0	0
LG Stylo 4	LG	phone	2018	360	720	3	0	0
LG Stylo 5	LG	phone	2019	360	720	3	0	0
LG K30	LG	phone	2018	360	640	2	0	0
LG K40	LG	phone	2019	360	720	2	0	0
LG K50	LG	phone	2019	360	760	2	0	0
LG W30	LG	phone	2019	360	760	2	0	0
LG K51S	LG	phone	2020	360	800	2	0	0
LG K61	LG	phone	2020	360	780	3	0	0
LG G Pad 5 10.1	LG	tablet	2019	600	960	2	0	0
HTC One	HTC	phone	2013	360	640	3	0	0
HTC One M8	HTC	phone	2014	360	640	3	0	0
HTC One M9	HTC	phone	2015	360	640	3	0	0
HTC U Ultra	HTC	phone	2017	360	640	4	0	0
HTC U11	HTC	phone	2017	360	640	4	0	0
HTC U11+	HTC	phone	2017	360	720	4	0	0
HTC U12+	HTC	phone	2018	360	720	4	0	0
HTC Wildfire X	HTC	phone	2019	360	760	2	0	0
HTC Desire 19s	HTC	phone	2019	360	760	2	0	0
BlackBerry Z10	BlackBerry	phone	2013	384	640	2	0	0
BlackBerry Z30	BlackBerry	phone	2013	360	640	2	0	0
BlackBerry Leap	BlackBerry	phone	2015	390	695	1.85	0	0
BlackBerry Priv	BlackBerry	phone	2015	360	640	4	0	0
BlackBerry KEYone	BlackBerry	phone	2017	360	540	3	0	0
BlackBerry PlayBook	BlackBerry	tablet	2011	600	1024	1	0	0
Nokia N9	Nokia	phone	2011	480	854	1	0	0
Lumia 520	Nokia	phone	2013	320	533	1.5	0	0
Lumia 1520	Nokia	phone	2013	432	768	2.5	0	0
Lumia 950	Microsoft	phone	2015	360	640	4	0	0
Lumia 950 XL	Microsoft	phone	2015	411	731	3.5	0	0
Lumia 650	Microsoft	phone	2016	360	640	2	0	0
Surface RT	Microsoft	tablet	2012	768	1366	1	0	0
Surface 2	Microsoft	tablet	2013	720	1280	1.5	0	0
Surface Pro	Microsoft	tablet	2013	720	1280	1.5	0	0
Surface Pro 2	Microsoft	tablet	2013	720	1280	1.5	0	0
Surface Pro 3	Microsoft	tablet	2014	960	1440	1.5	0	0
Surface Pro 4	Microsoft	tablet	2015	912	1368	2	0	0
Surface Pro (5th gen)	Microsoft	tablet	2017	912	1368	2	0	0
Surface Pro 6	Microsoft	tablet	2018	912	1368	2	0	0
Surface Pro 7	Microsoft	tablet	2019	912	1368	2	0	0
Surface Pro X	Microsoft	tablet	2019	960	1440	2	0	0
Surface Pro 10	Microsoft	tablet	2024	960	1440	2	0	0
Surface Book	Microsoft	laptop	2015	1500	1000	2	0	0
Surface Laptop	Microsoft	laptop	2017	1504	1003	1.5	0	0
Surface Laptop 3 13.5"	Microsoft	laptop	2019	1504	1003	1.5	0	0
Surface Laptop 3 15"	Microsoft	laptop	2019	1664	1110	1.5	0	0
Surface Book 3 13.5"	Microsoft	laptop	2020	1500	1000	2	0	0
Surface Book 3 15"	Microsoft	laptop	2020	1620	1080	2	0	0
Surface Duo	Microsoft	foldable	2020	540	720	2.5	0	0
Surface Duo (unfolded)	Microsoft	foldable	2020	1114	720	2.5	0	0
Kindle Fire	Amazon	tablet	2011	600	1024	1	0	0
Kindle Fire HD 8.9	Amazon	tablet	2012	800	1280	1.5	0	0
Kindle Fire HDX	Amazon	tablet	2013	800	1280	2	0	0
Zenbook 17 Fold OLED	Asus	foldable	2022	853	1280	1.5	0	0
Zenbook 17 Fold OLED (unfolded)	Asus	foldable	2022	1706	1280	1.5	0	0
Lenovo K900	Lenovo	phone	2013	360	640	3	0	0
ThinkPad P14s Gen 6	Lenovo	laptop	2025	1707	1067	1.5	0	0
Chromebook 14a	HP	laptop	2026	1366	768	1	0	0
OmniBook 5 AI 14"	HP	laptop	2026	1536	960	1.25	0	0
E2222H 22" Monitor	Dell	desktop	2021	1920	1080	1	0	0
JioPhone 2	Jio	phone	2018	240	320	1	0	0
Laptop 1280x800	Generic	laptop	2026	1280	800	1	0	0
Laptop 1366x768	Generic	laptop	2026	1366	768	1	0	0
Laptop 1440x900 HiDPI	Generic	laptop	2026	1440	900	2	0	0
Laptop with touch 1280x950	Generic	laptop	2026	1280	950	1	0	0
Laptop 1920x1080 at 125%	Generic	laptop	2026	1536	864	1.25	0	0
Laptop 1920x1080 at 150%	Generic	laptop	2026	1280	720	1.5	0	0
Desktop 1440x900	Generic	desktop	2026	1440	900	1	0	0
Desktop 1920x1080	Generic	desktop	2026	1920	1080	1	0	0
Desktop 2560x1440	Generic	desktop	2026	2560	1440	1	0	0
Desktop 3840x2160	Generic	desktop	2026	3840	2160	1	0	0
Desktop 3840x2160 at 150%	Generic	desktop	2026	2560	1440	1.5	0	0
"""#
}
