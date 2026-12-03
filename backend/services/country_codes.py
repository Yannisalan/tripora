"""ISO 3166-1 alpha-2 country codes, looked up by country name.

Used only by ``services.openweather_service`` to turn a destination such as
"Paris, France" into the ``Paris,FR`` form OpenWeather's Geocoding API
understands, and to keep a country-only destination ("Japan") from resolving
to an unrelated town that happens to share its name.

Names are matched case- and accent-insensitively, in English plus the other
app languages (French, German, Spanish, Italian, Portuguese) and for the
main dependent territories (see ``services.country_names_i18n``). A few
common aliases ("USA", "UK", "Holland", ...) are included; anything not
listed simply does not narrow the geocoding search.
"""

import unicodedata

from services.country_names_i18n import LOCALIZED, TERRITORIES

_COUNTRIES = {
    "AD": ["Andorra"],
    "AE": ["United Arab Emirates", "UAE"],
    "AF": ["Afghanistan"],
    "AG": ["Antigua and Barbuda"],
    "AL": ["Albania"],
    "AM": ["Armenia"],
    "AO": ["Angola"],
    "AR": ["Argentina"],
    "AT": ["Austria"],
    "AU": ["Australia"],
    "AW": ["Aruba"],
    "AZ": ["Azerbaijan"],
    "BA": ["Bosnia and Herzegovina", "Bosnia"],
    "BB": ["Barbados"],
    "BD": ["Bangladesh"],
    "BE": ["Belgium"],
    "BF": ["Burkina Faso"],
    "BG": ["Bulgaria"],
    "BH": ["Bahrain"],
    "BI": ["Burundi"],
    "BJ": ["Benin"],
    "BN": ["Brunei"],
    "BO": ["Bolivia"],
    "BR": ["Brazil"],
    "BS": ["Bahamas", "The Bahamas"],
    "BT": ["Bhutan"],
    "BW": ["Botswana"],
    "BY": ["Belarus"],
    "BZ": ["Belize"],
    "CA": ["Canada"],
    "CD": ["Democratic Republic of the Congo", "DR Congo", "DRC"],
    "CF": ["Central African Republic"],
    "CG": ["Republic of the Congo", "Congo"],
    "CH": ["Switzerland"],
    "CI": ["Ivory Coast", "Cote d'Ivoire"],
    "CL": ["Chile"],
    "CM": ["Cameroon"],
    "CN": ["China"],
    "CO": ["Colombia"],
    "CR": ["Costa Rica"],
    "CU": ["Cuba"],
    "CV": ["Cape Verde", "Cabo Verde"],
    "CY": ["Cyprus"],
    "CZ": ["Czechia", "Czech Republic"],
    "DE": ["Germany"],
    "DJ": ["Djibouti"],
    "DK": ["Denmark"],
    "DM": ["Dominica"],
    "DO": ["Dominican Republic"],
    "DZ": ["Algeria"],
    "EC": ["Ecuador"],
    "EE": ["Estonia"],
    "EG": ["Egypt"],
    "ER": ["Eritrea"],
    "ES": ["Spain"],
    "ET": ["Ethiopia"],
    "FI": ["Finland"],
    "FJ": ["Fiji"],
    "FM": ["Micronesia"],
    "FR": ["France"],
    "GA": ["Gabon"],
    "GB": [
        "United Kingdom", "UK", "Great Britain", "Britain",
        "England", "Scotland", "Wales", "Northern Ireland",
    ],
    "GD": ["Grenada"],
    "GE": ["Georgia"],
    "GH": ["Ghana"],
    "GM": ["Gambia", "The Gambia"],
    "GN": ["Guinea"],
    "GQ": ["Equatorial Guinea"],
    "GR": ["Greece"],
    "GT": ["Guatemala"],
    "GW": ["Guinea-Bissau"],
    "GY": ["Guyana"],
    "HK": ["Hong Kong"],
    "HN": ["Honduras"],
    "HR": ["Croatia"],
    "HT": ["Haiti"],
    "HU": ["Hungary"],
    "ID": ["Indonesia"],
    "IE": ["Ireland"],
    "IL": ["Israel"],
    "IN": ["India"],
    "IQ": ["Iraq"],
    "IR": ["Iran"],
    "IS": ["Iceland"],
    "IT": ["Italy"],
    "JM": ["Jamaica"],
    "JO": ["Jordan"],
    "JP": ["Japan"],
    "KE": ["Kenya"],
    "KG": ["Kyrgyzstan"],
    "KH": ["Cambodia"],
    "KI": ["Kiribati"],
    "KM": ["Comoros"],
    "KN": ["Saint Kitts and Nevis"],
    "KP": ["North Korea"],
    "KR": ["South Korea", "Korea"],
    "KW": ["Kuwait"],
    "KZ": ["Kazakhstan"],
    "LA": ["Laos"],
    "LB": ["Lebanon"],
    "LC": ["Saint Lucia"],
    "LI": ["Liechtenstein"],
    "LK": ["Sri Lanka"],
    "LR": ["Liberia"],
    "LS": ["Lesotho"],
    "LT": ["Lithuania"],
    "LU": ["Luxembourg"],
    "LV": ["Latvia"],
    "LY": ["Libya"],
    "MA": ["Morocco"],
    "MC": ["Monaco"],
    "MD": ["Moldova"],
    "ME": ["Montenegro"],
    "MG": ["Madagascar"],
    "MH": ["Marshall Islands"],
    "MK": ["North Macedonia", "Macedonia"],
    "ML": ["Mali"],
    "MM": ["Myanmar", "Burma"],
    "MN": ["Mongolia"],
    "MO": ["Macau", "Macao"],
    "MR": ["Mauritania"],
    "MT": ["Malta"],
    "MU": ["Mauritius"],
    "MV": ["Maldives"],
    "MW": ["Malawi"],
    "MX": ["Mexico"],
    "MY": ["Malaysia"],
    "MZ": ["Mozambique"],
    "NA": ["Namibia"],
    "NE": ["Niger"],
    "NG": ["Nigeria"],
    "NI": ["Nicaragua"],
    "NL": ["Netherlands", "The Netherlands", "Holland"],
    "NO": ["Norway"],
    "NP": ["Nepal"],
    "NR": ["Nauru"],
    "NZ": ["New Zealand"],
    "OM": ["Oman"],
    "PA": ["Panama"],
    "PE": ["Peru"],
    "PG": ["Papua New Guinea"],
    "PH": ["Philippines", "The Philippines"],
    "PK": ["Pakistan"],
    "PL": ["Poland"],
    "PR": ["Puerto Rico"],
    "PS": ["Palestine"],
    "PT": ["Portugal"],
    "PW": ["Palau"],
    "PY": ["Paraguay"],
    "QA": ["Qatar"],
    "RO": ["Romania"],
    "RS": ["Serbia"],
    "RU": ["Russia"],
    "RW": ["Rwanda"],
    "SA": ["Saudi Arabia"],
    "SB": ["Solomon Islands"],
    "SC": ["Seychelles"],
    "SD": ["Sudan"],
    "SE": ["Sweden"],
    "SG": ["Singapore"],
    "SI": ["Slovenia"],
    "SK": ["Slovakia"],
    "SL": ["Sierra Leone"],
    "SM": ["San Marino"],
    "SN": ["Senegal"],
    "SO": ["Somalia"],
    "SR": ["Suriname"],
    "SS": ["South Sudan"],
    "ST": ["Sao Tome and Principe"],
    "SV": ["El Salvador"],
    "SY": ["Syria"],
    "SZ": ["Eswatini", "Swaziland"],
    "TD": ["Chad"],
    "TG": ["Togo"],
    "TH": ["Thailand"],
    "TJ": ["Tajikistan"],
    "TL": ["Timor-Leste", "East Timor"],
    "TM": ["Turkmenistan"],
    "TN": ["Tunisia"],
    "TO": ["Tonga"],
    "TR": ["Turkey", "Turkiye"],
    "TT": ["Trinidad and Tobago"],
    "TV": ["Tuvalu"],
    "TW": ["Taiwan"],
    "TZ": ["Tanzania"],
    "UA": ["Ukraine"],
    "UG": ["Uganda"],
    "US": [
        "United States", "United States of America", "USA", "US",
        "America",
    ],
    "UY": ["Uruguay"],
    "UZ": ["Uzbekistan"],
    "VA": ["Vatican City", "Vatican"],
    "VC": ["Saint Vincent and the Grenadines"],
    "VE": ["Venezuela"],
    "VN": ["Vietnam", "Viet Nam"],
    "VU": ["Vanuatu"],
    "WS": ["Samoa"],
    "YE": ["Yemen"],
    "ZA": ["South Africa"],
    "ZM": ["Zambia"],
    "ZW": ["Zimbabwe"],
}


def fold(text: str) -> str:
    """Case-, accent- and whitespace-insensitive form of ``text``."""
    decomposed = unicodedata.normalize("NFKD", text or "")
    stripped = "".join(c for c in decomposed if not unicodedata.combining(c))
    return " ".join(stripped.casefold().replace("’", "'").split())


# Names that are also a US state. "Atlanta, Georgia" must not be narrowed to
# the country Georgia, so these never map to a country code; the qualifier is
# then matched against each result's state instead.
_ALSO_A_US_STATE = {"georgia", "georgie"}

# Countries whose capital carries the country's own name. A destination that
# is only one of these names ("Singapore", "Monaco") is a city, not a
# country-only destination.
CITY_STATES = frozenset({"SG", "MC", "VA", "SM", "LU", "DJ", "HK", "MO", "GI"})


def _build_index():
    index = {}
    for table in (_COUNTRIES, LOCALIZED, TERRITORIES):
        for code, names in table.items():
            for name in names:
                key = fold(name)
                if not key or key in _ALSO_A_US_STATE:
                    continue
                if index.setdefault(key, code) != code:
                    raise ValueError(
                        f"country name {name!r} maps to {index[key]} and {code}"
                    )
    return index


_BY_NAME = _build_index()
_CODES = frozenset(_COUNTRIES) | frozenset(TERRITORIES)


def country_code_for(text: str):
    """Return the ISO alpha-2 code for a country name (or for an alpha-2 code
    itself), or ``None`` when ``text`` is not a known country."""
    folded = fold(text)
    if not folded:
        return None
    if folded in _BY_NAME:
        return _BY_NAME[folded]
    upper = folded.upper()
    if len(upper) == 2 and upper in _CODES:
        return upper
    return None
