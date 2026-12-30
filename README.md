# ArtScraper

Nativní aplikace pro macOS na hledání obrazových referencí.

- **Jméno nebo text:** umělec, téma nebo adresa nástěnky. U autora ukazuje, jak je autorství doložené.
- **Obrázek:** jeden či víc obrazů s výřezem, řazení podle vizuální blízkosti (Apple Vision).

Zdroje: Pinterest (bez přihlášení i s ním) a volitelně Google obrázky přes SerpAPI (klíč v Nastavení, ukládá se do Klíčenky).

## Sestavení

```bash
./script/build_and_run.sh
```

Testy (živé proti Pinterestu jen s `ARTSCRAPER_LIVE=1`):

```bash
swift test --build-system native
```

`--build-system native` je nutné: nový sestavovací systém SwiftPM neunese dvojtečku v cestě (`Obrazky:art`).

## Kód

`macos/Sources/ArtScraper/Core` obsahuje klienta Pinterestu, filtraci, řazení a stahování.
Když hledání začne hlásit „Pinterest změnil odpověď“, oprava patří do `PinterestParsing.swift` nebo `PinterestClient.swift`.

## Původ a licence

Protokol dotazů na Pinterest vychází z projektu [pinterest-dl](https://github.com/sean1832/pinterest-dl) (Apache 2.0, viz `LICENSE`).
Aplikace není s Pinterestem spojena.
