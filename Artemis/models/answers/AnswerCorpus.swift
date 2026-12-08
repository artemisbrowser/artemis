// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

/// ordinary searches and addresses that ask the bar for nothing: no answer may fire on any of them
nonisolated enum AnswerCorpus {
    private static func each(_ stems: [String], _ tails: [String]) -> [String] {
        stems.flatMap { stem in tails.map { stem + $0 } }
    }

    static let queries: [String] =
        [
            "time difference", "moon phases", "phases of the moon explained", "orthodox easter", "pascha", "working days", "working days in a year",
            "10 working days", "business days", "in 3 words", "5 minutes", "3pm - 2", "1h 30m", "2 hours of sleep", "after 3pm", "element of surprise",
            "symbol for love", "gold", "element", "atomic number", "the fifth element", "phi", "dalton", "parsec", "gravity", "light years away",
            "absolute zero vodka", "speed of light movie", "time difference calculator", "working days calculator", "periodic table", "element 119",
            "atomic mass of plutonium", "lead symbol", "iron man", "week days", "minutes after midnight film",
            "area of circle", "area of expertise", "area of france wine", "ww2", "world war 2 movies", "titanic", "when was titanic released", "next olympics tickets", "cold war documentary", "capital one", "money heist", "france", "population growth", "volume of a book", "area of triangle 3 4", "volume of sphere radius 3cm", "life of pi",
            "pi to 101 digits", "digits of pi", "random number generator", "coin", "dice", "roll", "flip", "random", "pick one", "dice roll game",
            "hypotenuse", "volume 2", "area 51", "perimeter fence", "surface area", "roll 99d6", "random number 5 to 5", "flip a coin online",
            "born to run", "born in the usa", "born 2 die", "how old is the earth", "age of empires", "how old is the earth now", "spell check",
            "spelling bee", "love in numbers", "roman numerals", "mix", "civil", "forty two", "new year", "next year", "2027 calendar",
            "2001 a space odyssey", "1984 george orwell", "happy new year", "full moon", "harvest moon", "new moon twilight", "winter is coming",
            "summer of 69", "spring awakening", "fall guys", "week number 53", "week 12 nfl", "when is summer over", "when is diwali",
            "clocks coldplay", "ramadan recipes", "passover seder", "lent recipes", "midsummer murders", "equinox gym", "year in review",
            "in words", "words in numbers", "day of the triffids", "days left to live", "is 1 prime", "average 3", "sum 41", "mean girls",
            "average 3 bedroom house price", "median income", "factors of production", "gcd", "prime video", "amazon prime", "is amazon prime worth it",
            "reverse image search", "reverse osmosis", "uppercase letters", "lowercase alphabet", "title case converter", "md5 hash generator",
            "sha256 checksum", "base64 decode online", "base64 encoder", "url decode tool", "url encode javascript", "length of a football pitch",
            "word count", "sum of all fears", "the sum of us", "average joe", "mean streets", "choose life", "5 choose",
        ]
        + each(
            [
                "iphone 15", "iphone 16 pro", "iphone 17 pro max", "galaxy s24", "galaxy s25 ultra", "pixel 9", "pixel 10 pro", "ps5",
                "playstation 5", "xbox series x", "xbox 360", "rtx 4090", "rtx 5080", "rx 7900 xt", "ryzen 7 7800x3d", "core i9 14900k",
                "macbook air m3", "macbook pro 16", "ipad pro 13", "ipad mini 7", "airpods pro 2", "apple watch series 10", "windows 11",
                "ios 18", "macos 15", "switch 2", "gopro hero 12", "kindle 11", "surface pro 9", "thinkpad x1 carbon", "boeing 737",
                "boeing 787 9", "airbus a320", "airbus a380", "bmw m3", "bmw 320d", "audi a4", "tesla model 3", "ford f 150", "porsche 911",
                "mazda 3", "peugeot 208", "fiat 500", "mini cooper s", "lg c3", "sony a7 iv", "sony wh 1000xm5", "canon r5", "nikon z6",
                "dji mini 4", "quest 3", "fitbit charge 6", "garmin forerunner 265", "oneplus 12", "nothing phone 2", "steam deck oled",
                "raspberry pi 5", "arduino uno r4", "dyson v15", "roomba j7", "lego 10497", "ikea kallax 4x4", "wd40", "3m command strips",
                "5g router", "4k monitor", "8k tv", "12v battery", "20w charger", "50mm lens", "5w30 oil", "100m sprint", "401k",
            ],
            ["", " review", " price", " vs", " specs", " release date", " case", " battery life", " manual", " deals"])
        + each(
            [
                "99 problems", "7 rings", "1999 prince", "22 taylor swift", "505 arctic monkeys", "4 minutes madonna",
                "50 ways to leave your lover", "one in a million", "time after time", "time of my life", "the time machine",
                "a day in the life", "8 days a week", "seven nation army", "in the air tonight", "back to black", "weather report band",
                "sunset boulevard", "sunrise avenue", "kind of blue", "pound the alarm", "in da club", "blinding lights", "24k magic",
                "2001 a space odyssey", "12 angry men", "se7en", "28 days later", "500 days of summer", "10 things i hate about you",
                "21 jump street", "district 9", "apollo 13", "the 100", "stranger things season 5", "60 minutes", "days of thunder",
                "a week in december", "year of the cat", "day tripper", "the flight attendant", "flight of the conchords",
                "once upon a time in hollywood", "time in a bottle", "big time rush", "emily in paris", "an american in paris",
                "lost in translation", "men in black", "alice in chains", "where is my mind",
                "30 seconds to mars", "9 to 5", "5 seconds of summer", "3 doors down", "4 non blondes", "9 inch nails", "blink 182",
                "sum 41", "catch 22", "area 51", "route 66", "studio 54", "7 of 9", "2 broke girls", "3 body problem", "7 days to die",
                "30 days of night", "2 weeks notice", "28 weeks later", "100 years of solitude", "40 days and 40 nights", "3 days grace",
                "10 years after", "last week tonight", "days of our lives", "new year's day u2", "the green mile", "six feet under",
            ],
            ["", " lyrics", " chords", " cast", " soundtrack", " ending explained"])
        + each(
            ["what happened to ", "how to make ", "why is ", "who invented ", "when was ", "where can i buy ", "how many people use ", "is it safe to eat ", "best way to learn ", "reddit "],
            [
                "a monad", "the capital of peru", "my ip", "quicksort", "love", "inflation", "a 401k", "the day of the jackal",
                "the year of the dragon", "pound cake", "a kilometer", "the pound sterling", "an inch of rain", "a time zone",
                "the weather forecast made", "a map projection", "wikipedia funded", "google translate", "flight mode", "a parcel locker",
                "the metric system", "the euro", "bitcoin", "sourdough", "rust", "swift concurrency", "liquid glass", "a vpn", "the dollar sign",
                "daylight saving time", "a leap year", "celsius", "a calendar week", "a boarding pass",
                "the colour purple", "hex colours", "a dictionary attack", "a unit test", "currency hedging", "sunset photography",
                "a week planner", "the 12 days of christmas", "a 5 a day diet", "the 7 wonders", "a 3 point turn", "the 4 day week",
            ])
        + each(
            [
                "git rebase -i head~3", "npm install react@18.2.0", "printf(\"%d\", x)", "array.map(x => x * 2)", "for i in 0..<10",
                "select * from users where id = 5", "x = 5", "a + b", "0.1 + 0.2 != 0.3", "#include <stdio.h>", "#define max 10",
                "chmod 755", "kill -9", "ls -la", "docker run -p 8080:80", "curl -x post", "python3 -m venv", "max(a, b)", "sin wave",
                "log4j", "sqrt", "x^2 + y^2 = r^2", "f(x) = 2x + 1", "2x + 3 = 7", "int main()", "i++", "c++ 20", "c# 12", ".net 8",
                "es6", "utf-8", "base64", "sha256", "127.0.0.1", "192.168.1.1", "8.8.8.8", "map function javascript", "map reduce",
                "hashmap vs treemap", "#define", "translate3d css", "css translate", "time.sleep(5)", "datetime.now()",
                "timedelta(days=7)", "new date()", "weather api", "flight simulator sdk", "regex \\d{3}-\\d{4}", "array[0]", "arr[1:3]",
                "if x > 5", "while (i < 10)", "return 0", "exit code 137", "errno 13", "http 404", "error 500", "status 418", "port 443",
                "tls 1.3", "ipv6", "oauth 2.0", "web 3.0", "h264 vs h265", "mp3 to wav", "pdf to word", "png to jpg", "json to csv",
                "celsius to fahrenheit formula", "km to miles formula", "usd to eur api",
            ],
            ["", " error", " not working", " example", " stackoverflow"])
        + each(
            [
                "v1.2.3", "1.2.3", "10.15.7", "node 20.11.0", "python 3.12", "swift 6", "swift 6.2", "java 21", "ubuntu 24.04", "chrome 131",
                "ios 18.1.1", "macos 15.2", "xcode 16", "react 19", "vue 3", "angular 17", "rails 7.1", "django 5.0", "php 8", "php 8.3",
                "go 1.22", "rust 1.75", "kotlin 2.0", "typescript 5.4", "postgres 16", "mysql 8", "redis 7", "debian 12", "fedora 40",
                "android 15", "firefox 133", "safari 18", "webkit 620.1", "es2015", "c99", "c++23", "python2", "gpt 4", "llama 3",
            ],
            ["", " download", " release notes", " changelog", " breaking changes"])
        + each(
            [
                "020 7946 0958", "+44 20 7946 0958", "(555) 123-4567", "1-800-273-8255", "07700 900123", "+1 212 555 0100",
                "0800 1111", "911", "112", "999", "+49 30 901820", "555 0199", "0161 496 0000", "1 800 flowers",
"24/7", "9/11", "50/50", "20/20", "7/11", "10/10", "9-1-1", "90210", "sw1a 1aa",
            ],
            ["", " who called", " meaning"])
        + each(
            [
                "meeting on 3 march", "born 12 june 1990", "june 2025 calendar", "events december 2026", "christmas day 2026 tv",
                "july 4th fireworks", "2024 election results", "summer 2025 fashion", "q3 2025 earnings", "week 12 nfl", "day 3 ashes",
                "first day of spring", "labor day weekend", "this week in tech", "a year ago today", "new year resolutions",
                "happy new year 2027", "bank holidays 2027", "school term dates", "full moon december", "black friday deals 2026",
                "year 6 sats", "year in review", "day trips from london", "week 3 meal plan", "month of sundays", "day one app",
                "5 year plan", "10 year treasury", "30 day challenge", "90 day fiance", "7 day forecast", "3 day weekend", "12 week scan",
                "6 month old sleep", "2 year old tantrums", "18 month sleep regression", "1 day in rome", "2 days in paris", "3 weeks in japan",
            ],
            ["", " events", " news"])
        + each(
            [
                "wetter berlin", "météo paris", "tiempo en madrid", "uhrzeit new york", "que hora es", "5 km a millas",
                "100 euros en dólares", "traducir hola", "karte von berlin", "wie viel uhr ist es", "combien de jours avant noël",
                "天気 東京", "東京 時間", "1ドルは何円", "翻訳 英語", "погода москва", "сколько времени", "مرحبا", "안녕하세요 뜻", "你好 意思",
                "ça va", "c'est la vie", "la vie en rose", "mi casa es su casa", "das boot", "le monde", "el país", "der spiegel",
                "in vino veritas", "je ne sais quoi", "crème brûlée recette", "tortilla de patatas receta", "döner in berlin",
                "made in japan", "made in china", "wo ist der bahnhof", "où est la gare", "dónde está la biblioteca", "quanto costa",
                "que tiempo hace", "was ist das", "wie spät ist es", "qué día es hoy", "quel jour sommes nous", "今日は何曜日", "何時",
                "5 euros en livres", "20 grad celsius in fahrenheit umrechnen", "définition de liberté", "bedeutung von heimat",
            ],
            ["", " 2026"])
        + [
            "github.com", "https://example.com/a?b=1", "localhost:3000", "news.ycombinator.com", "bbc.co.uk/news", "x.com", "1.1.1.1",
            "a.co/d/123", "en.wikipedia.org/wiki/alan_turing", "file:///tmp/a.html", "about:blank", "mail.google.com/mail/u/0",
            "t.me/abc", "youtu.be/dqw4w9wgxcq", "amazon.com/dp/b0chx1w1xy", "example.com:8080/path", "ftp://ftp.example.com",
            "docs.rs/tokio/1.35.0", "pypi.org/project/numpy/2.0.0/", "127.0.0.1:5173", "[::1]:8080", "m3.material.io", "9to5mac.com",
            "1password.com", "3m.com", "7-eleven.com", "365.com", "4chan.org", "500px.com", "21st.dev", "maps.google.com",
            "translate.google.com", "weather.com", "time.is", "flightradar24.com", "xe.com/currencyconverter", "wiki.archlinux.org",
            "google map", "world map", "tube map", "site map", "mind map", "road map", "fortnite map", "minecraft map seed",
            "weather channel", "weather underground", "weather radar", "weather balloon", "weather girls",
            "under the weather", "new york times", "prime time", "full time jobs london", "part time work", "time magazine",
            "bedtime stories", "summer time sadness", "london time out", "a long time ago", "big time", "half time show",
            "where is my refund", "where is my phone", "what is my ip", "3 in 1 shampoo", "2 in 1 laptop",
            "4 in a row", "1 in 5 people", "10 to 1 odds", "7 up", "5 guys", "3m tape", "90s music", "80s fashion", "1 direction",
            "10 downing street", "221b baker street", "u2", "b52", "mp3", "h2o", "co2", "r2d2", "c3po", "3d printer", "a4 paper",
            "b12 vitamin", "50 cent", "$5 footlong", "$1 pizza", "5 pound note", "100 yen shop", "2 euro coin", "pound shop",
            "dollar tree", "euro 2028", "yen carry trade", "try catch", "php tutorial", "cad software", "sek hockey", "won ton soup",
            "rand paul", "real madrid", "#metoo", "#blacklivesmatter", "#1 hit", "#nofilter", "e", "x", "sin", "log", "max", "abs",
            "2 + 2 = 5", "1 + 1 = 2 proof", "4 8 15 16 23 42", "1 2 3 go", "3 x 3 eyes", "2 fast 2 furious", "ac dc", "ai 2027",
            "os 26", "la 2028", "am 1500 radio", "ba degree", "aa meetings", "ua jacket", "dl hughley", "kl divergence",
            "qr code", "lh2 tank", "ek cooling", "tp link", "sk hynix", "az 104", "ms 900", "is 456", "en 13501", "iso 9001",
            "din 912", "bs 1363", "nh hotels", "wiki", "wikileaks", "wikipedia", "define", "definition", "translate", "translation jobs",
            "translator app", "jobs in london", "hotels in paris", "restaurants in rome", "things to do in tokyo", "12 in german",
            "sunset lamp", "sunrise alarm clock", "tequila sunrise", "malibu sunset", "forecasting models", "temperature sensor",
            "20 of 50", "1 of 1", "01-02", "9-11", "24-7", "50-50", "007-1",
        ]
        // near-misses of the percentage, ratio, bit, modulo, timestamp and weekday answers
        + [
            "20% off sale", "20% off nike", "50% off", "tip of the iceberg", "tip calculator", "tip 20%", "10% tip", "tipping in japan",
            "percent change formula", "percent change calculator", "percentage increase", "what percent of people are left handed",
            "50 to 75", "what percent is a pass", "ratio 16:9", "16:9 ratio", "4:3 ratio tv", "aspect ratio", "ratio test",
            "ratio of boys to girls", "1920x1080 wallpaper", "4x4 off road", "x2", "2x", "0x", "3x3x", "3:10 to yuma", "at&t", "at&t 5g", "r&b", "q&a", "h&m", "m&s 3 for 2",
            "b&q", "a | b", "c++ << operator", "xor gate", "5 xor", "xor 5", "<<", ">> 2", "~", "~/.zshrc", "~5 minutes", "a & b",
            "minecraft mod 1.20", "3 mod apk", "12 mod", "mod 5", "sims 4 mod", "2**", "**kwargs", "python ** operator",
            "1700000000", "1700000000000", "unix timestamp converter", "epoch times", "epoch", "unix", "timestamp",
            "timestamp 12345", "unix 07700900123", "epoch 2024", "youtube timestamp link", "unix commands", "4 july in unix history",
            "weekday", "weekday of the year", "weekdays only", "weekday of week", "wednesday addams",
        ]
        // near-misses of currency pairs with no joiner, and of callsigns
        + [
            "try php", "php try", "pound for pound", "euro dollar parity", "5 dollar pizza", "20 pound note", "dollar bill", "yen press",
            "ces2025", "ces 2027", "eth2", "bel20", "lan8720", "sas94", "tap123", "fin2024", "asa 400", "klm", "ryr", "ryr61fxxx",
            "u2 360", "ana 787", "mas90", "dal 2024", "baw2024", "ryrabc", "lot 404", "w6 2000", "klm12",
            "pollen allergy", "grass pollen", "tree pollen", "aqi calculator", "indoor air quality",
            "air quality monitor", "car aqi", "best air quality", "weather on mars", "weather on 4 july 2099",
        ]

    /// searches that read both ways and still answer; kept here so a change to any is a decision
    static let borderline = [
        "random number", "uuid", "golden ratio", "speed of light", "element 79", "moon phase", "in 3 hours",
        "8 mile", "500 miles", "21 grams", "7 pounds", "midnight in paris", "0xdeadbeef",
        "movies in hindi", "harry potter in german", "#decade", "#facade", "#beef", "ac 120", "ba 747", "1 won",
        "map of the soul", "where is the love", "where is waldo", "what is love", "who is the boss", "weather report",
        "5 & 3", "1 | 2", "unix time", "epoch time", "20% off 80", "10 mod 3", "1939-1945", "2024-2025", "2024-25", "klm 747", "pound dollar",
        "black friday 2026", "minutes to midnight", "last christmas", "next friday", "2027 shrove tuesday", "mmxxvii", "week number",
    ]

    /// what the count grammar makes of its openers, units, relations and days: every one must answer
    static let counted: [String] =
        each(
            each(each(["", "how many ", "the number of "], ["seconds", "minutes", "hours", "days", "sleeps", "weeks", "months", "years"]),
                [" until ", " till ", " to ", " before ", " since ", " left until ", " to go until ", " are there until ", " have passed since "])
                + each(["how long", "time", "how much time"], [" until ", " till ", " since ", " is left until ", " has it been since "]),
            ["christmas", "easter 2030", "the next leap year", "4/12/2031", "next friday", "1 january 2030 at 6pm", "thanksgiving", "the last easter"])
        + each(
            each(["how long", "time"], [" until ", " since "]),
            each(["christmas", "6:37", "4/12/2031 6:37pm"], [" in seconds", " in minutes", " in hours"]) + ["boxing day in weeks", "new year's eve in days"])
        + each(
            each(["", "how many ", "the number of "], ["seconds", "minutes", "hours", "days", "weeks"]),
            each([" in a ", " are there in a ", " in one ", " per "], ["year", "leap year", "fortnight", "decade"]) + [" in february", " in 2028", " in 3 years"])
        + each(
            ["when is ", "when's ", "what date is ", "date of ", "days until ", "how long until ", "how many weeks until ", "time since ", "2028 ", "next "],
            [
                "shrove tuesday", "pancake day", "easter sunday", "whitsun", "st patrick's day", "hanukkah", "passover", "rosh hashanah",
                "yom kippur", "ramadan", "eid al-fitr", "eid al-adha", "thanksgiving", "halloween", "new year's eve", "bonfire night",
                "burns night", "midsummer", "summer solstice", "winter",
            ])
        + each(
            ["when is the ", "when's the next ", "days until the ", "how long since the last ", "how many hours until the next "],
            ["full moon", "new moon", "summer solstice", "spring equinox", "first day of winter", "solstice", "equinox"])
        + each(
            ["how old is someone born ", "how old am i if i was born ", "age born ", "how old is a person born on "],
            ["4/12/1990", "15 january 2000", "1 march 1975", "12 june 2010"])
        + each(["12", "1234", "3999", "999", "2027"], [" in words", " in roman numerals", " spelled out", " in roman"])
        + each(["twelve", "twenty three", "one hundred and five", "two thousand", "xiv", "mcmxcix"], [" in numbers", " in digits", " as a number"])
        + each(["is "], each(["97", "2027", "91", "1000000007"], [" prime", " a prime", " a prime number", " prime?"]))
        + each(["factors of ", "prime factors of ", "divisors of ", "factorise "], ["360", "28", "97", "1001", "720720"])
        + each(
            ["gcd of ", "gcd ", "hcf of ", "lcm of ", "lcm ", "average of ", "average ", "mean of ", "median of ", "median ", "sum of ", "sum "],
            ["12 and 18", "12 18", "48, 36 and 60", "4, 6, 10", "3 5 9 12"])
        + each(["what week is ", "week number of ", "which week is "], ["4 july 2027", "25 december", "1/11/23", "tomorrow"])
        + each(["time difference ", "time difference between "], ["london and tokyo", "new york and paris", "sydney and london", "india and dubai"])
        + each(["tokyo", "new york", "sydney", "india"], [" time difference"])
        + each(
            ["working days ", "business days ", "how many working days ", "week days ", "weekdays "],
            ["until 1 march", "until christmas", "since 1 december", "between 1 jan and 1 mar", "till easter"])
        + each(["10 ", "5 ", "1 "], each(["working days ", "business days "], ["from today", "after 1 march", "before christmas"]))
        + each(["3h 20m", "2 hours 30 minutes", "1h30", "1:30:00", "90 min"], [" + 45m", " - 15 minutes", " plus 2 hours"])
        + each(["3h 20m", "2 hours 30 minutes", "1:30:00", "2 hours and 5 minutes"], [" in minutes", " in seconds", " in hours"])
        + each(["90 minutes", "2 hours", "1h 30m"], [" after 3pm", " before 6am", " from now", " after 18:30"])
        + each(["3pm", "6:30am", "18:00"], [" + 2 hours", " - 45 minutes", " plus 1h 30m"])
        + each(["when is ", "days until ", "2028 ", "how long until "], ["orthodox easter", "greek easter", "orthodox good friday", "orthodox christmas"])
        + ["moon phase", "moon phase today", "what phase is the moon", "phase of the moon", "what is the moon phase", "moon tonight"]
        + each(
            ["", "what is the ", "what's the ", "what is the value of the "],
            ["speed of light", "planck constant", "gravitational constant", "boltzmann constant", "gas constant", "speed of sound", "elementary charge"])
        + each(
            ["atomic number of ", "atomic mass of ", "symbol for ", "what is the atomic number of ", "chemical symbol for ", "what's the atomic weight of "],
            ["gold", "iron", "oxygen", "tungsten", "sodium", "aluminum"])
        + each(["element ", "what is element ", "atomic number ", "element number "], ["1", "79", "118"])
        + each(
            ["", "what is the ", "calculate the ", "find the "],
            each(["area of a circle ", "circumference of a circle ", "volume of a sphere ", "surface area of sphere "], ["radius 5", "with radius 2.5", "diameter 10", "r = 3"])
                + each(["area of ", "perimeter of ", "diagonal of "], ["a square with side 4", "square 7", "rectangle 3 by 4", "a rectangle length 3 width 4"])
                + ["hypotenuse 3 4", "hypotenuse of 5 and 12", "area of triangle base 4 height 5", "volume of cylinder radius 2 height 5", "volume of cube side 3"])
        + each(["pi", "e"], each([" to ", " "], ["5 digits", "20 decimal places", "50 digits"])) + ["first 30 digits of pi", "first 100 digits of pi"]
        + ["flip a coin", "coin flip", "heads or tails", "toss a coin", "roll a dice", "roll a die", "roll dice", "roll 2 dice", "roll 2d6", "roll d20", "dice roll"]
        + each(["random number", "pick a random number", "generate a random number"], ["", " 1 to 10", " between 1 and 100", " from 5 to 50", " 1-6"])
        + ["uuid", "new uuid", "generate uuid", "random uuid", "pick one: tea, coffee or water", "choose between red and blue", "pick one of a, b, c"]
}
