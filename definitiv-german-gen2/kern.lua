-- Definitiv German Gen 2 – Kern
--
-- 1. Extraktion: Das Rezept der Edition nennt die Port-Symbole mit ihren Adressen in der DEUTSCHEN ROM; der
--    unveränderte Gen-2-Extraktor des Ports (RomExtractorGen2) läuft damit über die deutsche ROM des Spielers.
--    Dazu liest der Kern einige Stellen direkt (Menüköpfe, Koordinaten im DE-Code, Tastaturen, Kachelbilder).
--    Das Ergebnis liegt im Mod-Cache, solange ROM, Mod und Port gleich bleiben.
-- 2. Übernehmen: nur Anzeigeinhalte (Texte, Namen, Beschreibungen, Pokédex, Orts- und Stockwerksnamen, Schrift,
--    Bilder mit Schrift); Spieldaten bleiben, wie sie sind.  Skripttexte (Data.gen2Text) heißen im Port nach ihrer
--    Adresse in der EN-ROM („bank:addr“); das Rezept ordnet jedem EN-Schlüssel die DE-Adresse zu (g2t, g2s).
-- 3. Haken: wo der Port Lage, Breite oder Wortlaut fest nach der EN-ROM setzt, wird die Zeichen- bzw.
--    Aufbaufunktion umhüllt und auf die Werte der DE-ROM umgesetzt.  Jeder Haken prüft, ob die Port-Funktion
--    noch da ist; schlägt einer fehl, steht das im Log (K.start: haken).
return function(mod, MODVERSION)
  local GameVersion = require("src.core.GameVersion")
  local RomExtractorGen2 = require("src.import.RomExtractorGen2")
  local Version = require("src.core.Version")
  local Opcodes = require("src.script.gen2.Opcodes")

  local G = assert(load(mod:read("gemeinsam.lua"), "@gemeinsam.lua"))()(mod)
  local K = {}
  local kopie = G.kopie
  local unpack = table.unpack or unpack

  local IMPORT = { gold = "gold_de", silver = "silber_de", crystal = "kristall_de" }

  -- f(...) geschützt aufrufen, danach in jedem Fall zurueck() (vorübergehend ersetzte Funktionen wiederherstellen),
  -- Fehler weiterreichen, sonst die Rückgabewerte von f
  local function danach(zurueck, f, ...)
    local erg = { pcall(f, ...) }
    zurueck()
    if not erg[1] then error(erg[2], 0) end
    return unpack(erg, 2)
  end

  -- Kachelbild (Graustufen, Farbe 0 durchsichtig) aus Pixelwerten 0–3 als Ziffernkette, Zeile für Zeile
  local function obj_bild(pix, breite, hoehe)
    local SCHATTEN = { 255, 170, 85, 0 }
    local id = love.image.newImageData(breite, hoehe)
    for i = 1, breite * hoehe do
      local w = tonumber(pix:sub(i, i))
      local g = SCHATTEN[w + 1] / 255
      id:setPixel((i - 1) % breite, math.floor((i - 1) / breite), g, g, g, w == 0 and 0 or 1)
    end
    local img = love.graphics.newImage(id)
    img:setFilter("nearest", "nearest")
    return img
  end

  -- ================================================================ 1. Extraktion

  -- Manifest des Ports mit den Symbolen der DE-ROM und dem deutschen Zeichensatz
  local function manifest(edition, rezept, Z)
    local m = G.rom_manifest(edition)
    local syms = {}
    for name, ort in pairs(m.symbols) do
      if ort[2] >= 0x8000 then syms[name] = ort end  -- RAM bleibt; ROM nur mit belegter DE-Adresse
    end
    for name, ort in pairs(rezept.s) do syms[name] = { ort[1], ort[2] } end
    m.symbols = syms
    m.symbolRevisions = nil
    Z.anwenden(m)
    return m
  end

  -- Pokédex der deutschen Editionen: Kategorie@, Größe (1 Byte, Dezimeter), Gewicht (2 Byte, Hektogramm), dann zwei
  -- Seiten Text (wie Gen 1 DE).  Der Port zeigt metrische Werte über heightM / weightKg (src/ui/gen2/PokedexMenu.lua).
  local function pokedexDe(self)
    self:beginStage("Pokedex")
    local consts = self.manifest.constants
    local speciesOrder = consts.speciesOrder or {}
    local charmap = self.manifest.charmap or {}
    local entries = {}
    for index, species in ipairs(speciesOrder) do
      local asset = self.manifest.pokemonAssets[species]
      local symbol = asset and asset.dexLabel and self.symbols[asset.dexLabel]
      if symbol and species ~= "UNUSED" then
        local bank, address = symbol[1], symbol[2]
        local kind, consumed = self.rom:readString(bank, address, charmap, 0x50, 24)
        local at = address + consumed
        local dm = self.rom:byte(bank, at)
        local hg = self.rom:word(bank, at + 1)
        local text, n1 = self.rom:readString(bank, at + 3, charmap, 0x50, 256)
        local text2 = self.rom:readString(bank, at + 3 + n1, charmap, 0x50, 256)
        entries[species] = { id = species, dex = index, kind = kind, heightM = dm / 10, weightKg = hg / 10,
          text = text, text2 = text2 }
      end
    end
    local function readOrder(name, length)
      local s = self:symbol(name)
      local list = {}
      for i = 0, length - 1 do
        local id = self.rom:byte(s.bank, s.address + i)
        list[i + 1] = speciesOrder[id] or id
      end
      return list
    end
    local data = { generation = 2, entries = entries,
      newOrder = readOrder("NewPokedexOrder", #speciesOrder),
      alphabeticalOrder = readOrder("AlphabeticalPokedexOrder", #speciesOrder) }
    self:write("pokedex", data)
    return data
  end

  -- Ergebnisse der Stufen, die der Mod braucht (Name in data/generated → behalten)
  local BEHALTEN = { font = true, text = true, rom_text = true, pokemon = true, moves = true, items = true,
    type_chart = true, trainers = true, pokedex = true, landmarks = true, events = true, oak_speech = true,
    menu_gfx = true, credits = true, diploma = true, title = true, trade = true, intro = true, maps = true,
    tilesets = true, scripts = true }

  -- Anzeige-Zeichenketten eines Skripts (Menüeinträge samt Kastenmaßen, stringtotext, Briefe) je Befehlsnummer
  local function anzeige_von(befehle)
    local aus = {}
    for i, cmd in ipairs(befehle or {}) do
      if type(cmd) == "table" and (cmd.menu or cmd.string or cmd.mail) then
        aus[i] = { op = cmd.op, menu = cmd.menu, string = cmd.string, mail = cmd.mail }
      end
    end
    return aus
  end

  -- Tastatur-Tafel der DE-ROM (data/text/name_input_chars.asm, mail_input_chars.asm): „zeilen“ Zeilen zu „breite“
  -- Bytes mit je „zellen“ Zeichen auf den geraden Spalten, danach die Umschaltzeile („klein LÖSCH ENDE“).  Ergebnis:
  -- Zellen als Zeichenfolgen des Ports ($7F = Leerzeichen) und die Anfangsspalten der drei Wörter der Umschaltzeile.
  local function tafel(ex, ort, zeilen, zellen, breite, charmap)
    local raster, adr = {}, ort[2]
    for r = 1, zeilen do
      local z = {}
      for c = 1, zellen do
        local x = ex.rom:byte(ort[1], adr + (c - 1) * 2)
        z[c] = x == 0x7F and " " or charmap[tostring(x)]
        if not z[c] then error(("Tastatur %02X:%04X: Zeichen $%02X unbekannt"):format(ort[1], ort[2], x)) end
      end
      raster[r] = z
      adr = adr + breite
    end
    local spalten, vorher_leer = {}, true
    for i = 0, breite - 1 do
      local leer = ex.rom:byte(ort[1], adr + i) == 0x7F
      if not leer and vorher_leer then spalten[#spalten + 1] = i end
      vorher_leer = leer
    end
    if #spalten ~= 3 then error(("Tastatur %02X:%04X: Umschaltzeile ohne drei Wörter"):format(ort[1], ort[2])) end
    -- erstes Wort der Umschaltzeile („klein“ auf der Großtafel, „GROß“ auf der Kleintafel)
    local wort = {}
    for i = spalten[1], breite - 1 do
      local x = ex.rom:byte(ort[1], adr + i)
      if x == 0x7F then break end
      wort[#wort + 1] = charmap[tostring(x)] or ""
    end
    return { zeilen = raster, spalten = spalten, wort = table.concat(wort) }
  end

  local function tasten_lesen(ex, t, charmap)
    return {
      name_klein = tafel(ex, t.name_klein, 4, 9, 17, charmap), name_gross = tafel(ex, t.name_gross, 4, 9, 17, charmap),
      box_klein = tafel(ex, t.box_klein, 5, 9, 17, charmap), box_gross = tafel(ex, t.box_gross, 5, 9, 17, charmap),
      brief_klein = tafel(ex, t.brief_klein, 5, 10, 19, charmap),
      brief_gross = tafel(ex, t.brief_gross, 5, 10, 19, charmap),
    }
  end

  -- Kachelkoordinate aus einem Befehl des DE-Codes (Befehl op, dann Adresse in der Kachelkarte ab karte, 20 breit)
  local function koord(ex, b, a, op, karte)
    if ex.rom:byte(b, a) ~= op then error(("%02X:%04X kein Befehl $%02X"):format(b, a, op)) end
    local v = ex.rom:word(b, a + 1) - karte
    return v % 20, math.floor(v / 20)
  end

  -- Kasten im DE-Code: ld hl, Kachel / ld b, Höhe / ld c, Breite
  local function kasten(ex, b, a, karte)
    if ex.rom:byte(b, a + 3) ~= 0x06 or ex.rom:byte(b, a + 5) ~= 0x0E then
      error(("%02X:%04X kein Kasten"):format(b, a))
    end
    local x, y = koord(ex, b, a, 0x21, karte)
    return x, y, ex.rom:byte(b, a + 4), ex.rom:byte(b, a + 6)
  end

  -- eine Zeile einer 2bpp-Kachel (zwei Bytes ab adr) als acht Pixelwerte 0–3 nach pix[basis …]
  local function kachelzeile(ex, b, adr, pix, basis)
    local lo, hi = ex.rom:byte(b, adr), ex.rom:byte(b, adr + 1)
    for bit = 7, 0, -1 do
      pix[basis + (7 - bit)] = (math.floor(lo / 2 ^ bit) % 2) + 2 * (math.floor(hi / 2 ^ bit) % 2)
    end
  end

  -- Lesestufen für Rezeptfelder: leser(feld, was, f) – beim Extrahieren daten[feld] = f(ex, rezept[feld], charmap);
  -- ein Fehler kommt als „was: Meldung“ in die Fehlerliste (dann kein Cache).  Felder ohne Eintrag im Rezept gibt es
  -- bei dieser Edition nicht.  Gelesen wird in der Reihenfolge der leser-Aufrufe.
  local LESER = {}
  local function leser(feld, was, f) LESER[#LESER + 1] = { feld = feld, was = was, f = f } end

  -- VM statt HM (Rezept vm): die DE-ROM nennt die Versteckten Maschinen „VM01“ … (GetTMHMName) und schreibt in der
  -- TM-Tasche „V1“ (tmhm.asm); der Port setzt beides selbst mit „HM“ bzw. „H“ zusammen (RomExtractorGen2
  -- extractItems tmLabel, PackMenu tmhmLabelFor)
  leser("vm", "VM", function(ex, r, cm)
    local p, t = r.praefix, r.tasche
    local praefix = ex.rom:readString(p[1], p[2], cm, 0x50, 4)
    return { praefix = praefix, tasche = cm[tostring(ex.rom:byte(t[1], t[2]))] }
  end)

  -- Uhr-Kasten im Hauptmenü (Rezept uhr, Gold/Silber): Kasten, Wochentag und Uhrzeit (decoord) aus dem DE-Code
  leser("uhr", "Uhr", function(ex, u)
    local k = u.kasten
    local x, y, h, w = kasten(ex, k[1], k[2], u.karte)
    return { x = x, y = y, h = h, w = w, tag = { koord(ex, u.tag[1], u.tag[2], 0x11, u.karte) },
      zeit = { koord(ex, u.zeit[1], u.zeit[2], 0x11, u.karte) } }
  end)

  -- Wochentagswahl (Rezept wochentag: SetDayOfWeek, timeset.asm): Kasten, Pfeilspalte (+10) und Lage des
  -- Wochentags (+20) aus dem DE-Code; der DE-Kasten ist eine Spalte breiter („DONNERSTAG“)
  leser("wochentag", "Wochentagswahl", function(ex, r)
    local b, a, karte = r[1], r[2], r.karte
    local x, y, h, w = kasten(ex, b, a, karte)
    local px = koord(ex, b, a + 10, 0x21, karte)
    local tx, ty = koord(ex, b, a + 20, 0x21, karte)
    return { x = x, y = y, h = h, w = w, px = px, tx = tx, ty = ty }
  end)

  -- Pfeile der Uhr- und Wochentagswahl (Rezept uhrpfeile: TimeSetUpArrowGFX, dahinter TimeSetDownArrowGFX, je 8 Bytes
  -- 1bpp): als acht Zeilen aus acht Bits (1 = Tinte)
  leser("uhrpfeile", "Uhr-Pfeile", function(ex, r)
    local function kachel(a)
      local zeilen = {}
      for i = 0, 7 do zeilen[i + 1] = ex.rom:byte(r[1], a + i) end
      return zeilen
    end
    return { oben = kachel(r[2]), unten = kachel(r[2] + 8) }
  end)

  -- AM/PM der Uhrzeit (Rezept ampm: PrintHoursMins .String_AM, dahinter .String_PM)
  leser("ampm", "AM/PM", function(ex, r, cm)
    local am = ex.rom:readString(r[1], r[2], cm, 0x50, 4)
    local pm = ex.rom:readString(r[1], r[2] + #am + 1, cm, 0x50, 4)
    return { am = am, pm = pm }
  end)

  -- Geschlecht in der Teamliste (Rezept teamgeschlecht: PlacePartyMonGender .male, dahinter .female und .unknown)
  leser("teamgeschlecht", "Teamliste Geschlecht", function(ex, r, cm)
    local aus, a = {}, r[2]
    for _, k in ipairs({ "male", "female", "unknown" }) do
      local t = ex.rom:readString(r[1], a, cm, 0x50, 12)
      aus[k] = t
      local n = 0
      while ex.rom:byte(r[1], a + n) ~= 0x50 and n < 12 do n = n + 1 end
      a = a + n + 1
    end
    return aus
  end)

  -- DVs der Trainer-Pokémon je Klasse (Rezept trainer_dvs: TrainerClassDVs, je Klasse zwei Bytes Angr/Vert, Init/Spez)
  leser("trainer_dvs", "Trainer-DVs", function(ex, r)
    local aus = {}
    for i = 0, r.anzahl - 1 do
      local a, b = ex.rom:byte(r[1], r[2] + 2 * i), ex.rom:byte(r[1], r[2] + 2 * i + 1)
      aus[i + 1] = { attack = math.floor(a / 16), defense = a % 16, speed = math.floor(b / 16), special = b % 16 }
    end
    return aus
  end)

  -- Karten-Flip, Münzfenster (Rezept muenzen): Kasten, Beschriftung (+10) und Zahl (+19) aus dem DE-Code
  leser("muenzen", "Münzfenster", function(ex, r)
    local b, a, karte = r[1], r[2], r.karte
    local x, y, h, w = kasten(ex, b, a, karte)
    local lx, ly = koord(ex, b, a + 10, 0x21, karte)
    local zx, zy = koord(ex, b, a + 19, 0x21, karte)
    return { x = x, y = y, h = h, w = w, lx = lx, ly = ly, zx = zx, zy = zy }
  end)

  -- Käferwettbewerb, Tausch-Bildschirm (Rezept kaefertausch, ContestDropOffMons): Spalte der Beschriftung „  GESU“
  -- und der KP-Zahl aus den hlcoord-Befehlen der DE-ROM (EN 5 und 11, DE eine Spalte weiter links)
  leser("kaefertausch", "Käfertausch", function(ex, r)
    local gx = koord(ex, r.gesu[1], r.gesu[2], 0x21, r.karte)
    local kx = koord(ex, r.kp[1], r.kp[2], 0x21, r.karte)
    return { gesu = gx, kp = kx }
  end)

  -- Diplom (Rezept diplom, PlaceDiplomaOnScreen): Wort „TRAINER“ (ld de / hlcoord), dann der Spielername – in der
  -- DE-ROM nicht an fester Spalte, sondern hinter dem Wort (ld h, b / ld l, c / inc hl) –, dann die Bestätigung
  -- (ld de / hlcoord); PlaceString setzt sie mit <NEXT> zwei Zeilen tiefer je Zeile
  leser("diplom", "Diplom", function(ex, r)
    local b, a, karte = r[1], r[2], r.karte
    if ex.rom:byte(b, a) ~= 0x11 then error(("%02X:%04X kein ld de"):format(b, a)) end
    local wx, wy = koord(ex, b, a + 3, 0x21, karte)
    local p, name = a + 12, nil
    if ex.rom:byte(b, p) == 0x60 and ex.rom:byte(b, p + 1) == 0x69 and ex.rom:byte(b, p + 2) == 0x23 then
      name = "hinter_wort"
    else
      name = { koord(ex, b, p, 0x21, karte) }
    end
    local tx, ty = koord(ex, b, p + 9, 0x21, karte)
    return { wort = { wx, wy }, name = name, text = { tx, ty } }
  end)

  -- Geschlechtswahl (Rezept geschlecht, Kristall): menu_coords aus dem MenuHeader der DE-ROM
  leser("geschlecht", "Geschlechtswahl", function(ex, r)
    local b, a = r[1], r[2]
    if ex.rom:byte(b, a) ~= 0x40 then error("kein MenuHeader") end
    return { y1 = ex.rom:byte(b, a + 1), x1 = ex.rom:byte(b, a + 2), y2 = ex.rom:byte(b, a + 3),
      x2 = ex.rom:byte(b, a + 4) }
  end)

  -- PC-Menüs (Rezept pcmenue): rechte Spalte aus dem MenuHeader der DE-ROM (menu_coords …, 12, x2 – „ITEM AUFNEHMEN“
  -- braucht eine Spalte mehr als „WITHDRAW ITEM“)
  leser("pcmenue", "PC-Menü", function(ex, r)
    local aus = {}
    for name, ort in pairs(r) do
      local flags = ex.rom:byte(ort[1], ort[2])
      if (flags ~= 0x40 and flags ~= 0x48) or ex.rom:byte(ort[1], ort[2] + 1) ~= 0 then
        error(("%02X:%04X kein MenuHeader"):format(ort[1], ort[2]))
      end
      aus[name] = ex.rom:byte(ort[1], ort[2] + 4) + 1
    end
    return aus
  end)

  -- Pokédex-Suche (Rezept dexsuche): die Typ-Tafel der DE-ROM (PokedexTypeSearchStrings, je 8 Zeichen + „@“, zuerst
  -- „  ----  “), in der Reihenfolge, in der das Rad sie durchläuft
  leser("dexsuche", "Dex-Suche", function(ex, r, cm)
    local b, a = r[1], r[2]
    local aus = {}
    for i = 0, 17 do
      if ex.rom:byte(b, a + i * 9 + 8) ~= 0x50 then error(("%02X:%04X keine Tafel"):format(b, a)) end
      local t = {}
      for j = 0, 7 do
        local x = ex.rom:byte(b, a + i * 9 + j)
        t[#t + 1] = x == 0x7F and " " or cm[tostring(x)] or error(("Zeichen $%02X"):format(x))
      end
      aus[i] = table.concat(t)
    end
    return aus
  end)

  -- Statusseite 2 (Rezept statusseite): Spalte des getragenen Items (hlcoord im DE-Code) und die zwei Kacheln, die
  -- die DE-ROM für „AP“ setzt (ld [hl], $32 / inc hl / ld [hl], $3E – fette Kacheln der Status-Grafik)
  leser("statusseite", "Statusseite", function(ex, r)
    local x, y = koord(ex, r.item[1], r.item[2], 0x21, r.karte)
    local kb, ka = r.ap[1], r.ap[2]
    if ex.rom:byte(kb, ka) ~= 0x36 or ex.rom:byte(kb, ka + 2) ~= 0x23 or ex.rom:byte(kb, ka + 3) ~= 0x36 then
      error(("%02X:%04X keine AP-Kacheln"):format(kb, ka))
    end
    return { item_x = x, item_y = y, ap = { ex.rom:byte(kb, ka + 1), ex.rom:byte(kb, ka + 4) } }
  end)

  -- Team-Untermenü (Rezept teammenue, mon_submenu.asm MonSubmenu .MenuHeader): linke Spalte des Kastens in der DE-ROM
  leser("teammenue", "Team-Untermenü", function(ex, r)
    local b, a = r[1], r[2]
    if ex.rom:byte(b, a) ~= 0x40 or ex.rom:byte(b, a + 1) ~= 0 or ex.rom:byte(b, a + 4) ~= 19 then
      error(("%02X:%04X kein MenuHeader"):format(b, a))
    end
    return ex.rom:byte(b, a + 2)
  end)

  -- Pokédex-Suche (Rezept suchbild): das 3×3-Kachel-OBJ in der Mitte der Suche (Kachelbogen 16 Kacheln breit, Zeilen
  -- im Abstand $100) und seine OBJ-Palette; die ROM zeigt sie über rOBP0 = %11100000 (Farbe 1 = Farbe 0)
  leser("suchbild", "Suchbild", function(ex, r)
    local g, pa = r.gfx, r.pal
    local pix = {}
    for ky = 0, 2 do
      for kx = 0, 2 do
        for zeile = 0, 7 do
          kachelzeile(ex, g[1], g[2] + ky * 0x100 + kx * 16 + zeile * 2, pix, (ky * 8 + zeile) * 24 + kx * 8 + 1)
        end
      end
    end
    local c = ex:colors(pa[1], pa[2], 4)
    return { pix = table.concat(pix), pal = { c[1], c[1], c[3], c[4] }, x = r.x, y = r.y }
  end)

  -- Brief schreiben (Rezept briefsymbol): der Umschlag oben links (vier 2bpp-Kacheln, OBJ oben links, rechts, unten
  -- links, rechts) und seine OBJ-Palette aus der DE-ROM
  leser("briefsymbol", "Briefsymbol", function(ex, r)
    local g, pa = r.gfx, r.pal
    local pix = {}
    for k = 0, 3 do
      local ox, oy = (k % 2) * 8, math.floor(k / 2) * 8
      for zeile = 0, 7 do
        kachelzeile(ex, g[1], g[2] + k * 16 + zeile * 2, pix, (oy + zeile) * 16 + ox + 1)
      end
    end
    return { pix = table.concat(pix), pal = ex:colors(pa[1], pa[2], 4) }
  end)

  -- Spielautomat, Einsatz (Rezept einsatz, slot_machine.asm Slots_AskBet .MenuHeader): menu_coords und die drei
  -- Einträge der DE-ROM (Kristall DE: Kasten 15,6 – 19,13, „3“ ohne Leerzeichen)
  leser("einsatz", "Einsatz", function(ex, r, cm)
    local b, a = r[1], r[2]
    if ex.rom:byte(b, a) ~= 0x40 or ex.rom:byte(b, a + 9) ~= 3 then
      error(("%02X:%04X kein MenuHeader"):format(b, a))
    end
    local w = { y1 = ex.rom:byte(b, a + 1), x1 = ex.rom:byte(b, a + 2), y2 = ex.rom:byte(b, a + 3),
      x2 = ex.rom:byte(b, a + 4), labels = {} }
    local adr = a + 10
    for i = 1, 3 do
      local t, n = ex.rom:readString(b, adr, cm, 0x50, 6)
      w.labels[i] = t
      adr = adr + n
    end
    return w
  end)

  -- Duellturm-Menü (Rezept turmmenue, Kristall): menu_coords des MenuHeaders der DE-ROM (y1, x1, y2, x2 ab Byte 1)
  leser("turmmenue", "Duellturm-Menü", function(ex, r)
    local b, a = r[1], r[2]
    return { ex.rom:byte(b, a + 1), ex.rom:byte(b, a + 2), ex.rom:byte(b, a + 3), ex.rom:byte(b, a + 4) }
  end)

  -- Ruhmeshalle (Rezept hof_trenner): das Zeichen hinter „<ID>№“, das DisplayHOFMon/HOF_AnimatePlayerPic mit
  -- `ld [hl], …` schreiben (EN „/“, DE „.“) – Bank/Adresse des Operanden
  leser("hof_trenner", "Ruhmeshalle", function(ex, r, cm)
    local z = cm[tostring(ex.rom:byte(r[1], r[2]))]
    if type(z) ~= "string" or z == "" then error("kein Trennzeichen") end
    return z
  end)

  -- Tastaturen (Rezept tasten): Namens-, Box- und Brieftafeln mit Ä Ö Ü ä ö ü ß und die Lage der Umschaltzeile
  leser("tasten", "Tastaturen", function(ex, r, cm) return tasten_lesen(ex, r, cm) end)

  -- Titelbild Gold/Silber (Rezept titel_streifen): der Untertitel „GOLDENE EDITION“ ist eine Spalte breiter als „GOLD
  -- VERSION“; die DE-ROM färbt den Streifen entsprechend breiter, der Port-Extraktor nimmt die EN-Breite fest →
  -- zusätzliche Kacheln nachfärben: Schatten je Pixel aus dem grauen Bild, Farbe je Schatten aus dem Streifen selbst
  local function titel_streifen(bilder, ts)
    if type(ts) ~= "table" or not (ts.de_w and ts.en_w and ts.de_w > ts.en_w) then return end
    pcall(function()
      local y0 = ts.y * 8
      for _, rel in ipairs({ "title/title_screen.png", "title/pokemon_logo.png" }) do
        local farbe, grau = bilder[rel], bilder["title/title_screen_gray.png"]
        if farbe and grau then
          local karte = {}
          for y = y0, y0 + 7 do
            for x = ts.x * 8, (ts.x + ts.en_w) * 8 - 1 do
              local g = grau:getPixel(x, y)
              local r, gg, b = farbe:getPixel(x, y)
              karte[math.floor(g * 255 + 0.5)] = karte[math.floor(g * 255 + 0.5)] or { r, gg, b }
            end
          end
          for y = y0, y0 + 7 do
            for x = (ts.x + ts.en_w) * 8, (ts.x + ts.de_w) * 8 - 1 do
              local f = karte[math.floor(grau:getPixel(x, y) * 255 + 0.5)]
              if f then farbe:setPixel(x, y, f[1], f[2], f[3], 1) end
            end
          end
        end
      end
    end)
  end

  -- Titelbild Kristall (Rezept titel_hoch): die ROM rollt den Hintergrund um hSCY = 8 Pixel nach oben (_TitleScreen;
  -- in DE- und EN-ROM gemessen), Logo, Untertitel und TM stehen eine Kachelzeile höher; die Copyright-Zeile liegt im
  -- Fenster (hWY $88) und bleibt.  Der Port-Extraktor legt das Bild ohne den Versatz an (src/import/CrystalMovie.lua
  -- extractTitle, Logo ab Pixelzeile 24) → Hintergrund im Bild um titel_hoch nach oben schieben.
  local function titel_hoch(bilder, hoch)
    if type(hoch) ~= "number" or hoch <= 0 then return end
    pcall(function()
      for _, rel in ipairs({ "title/crystal_screen.png", "title/crystal_screen_gray.png" }) do
        local b = bilder[rel]
        if b then
          local fenster = 17 * 8   -- Copyright-Zeile (Fenster)
          for y = 0, fenster - 1 do
            for x = 0, b:getWidth() - 1 do
              if y + hoch < fenster then
                b:setPixel(x, y, b:getPixel(x, y + hoch))
              else
                b:setPixel(x, y, b:getPixel(x, fenster - 1))
              end
            end
          end
        end
      end
    end)
  end

  -- Port-Texte (Menüs, Statuswerte, Engine-Meldungen …), deren Vorlage in der ROM steht (Rezept p, pk)
  local function porttexte(ex, rezept, m, daten, fehler)
    local ok, p, pk = pcall(G.porttexte_lesen, ex, rezept, m.charmap, { text = daten.rom_text or {},
      pokemon = daten.pokemon, moves = daten.moves, items = daten.items })
    if not ok then
      fehler[#fehler + 1] = "Port-Texte: " .. tostring(p)
      return
    end
    -- PokéCom-Uhr: die DE-ROM führt „ WEITER▶“ als eine Zeichenkette, den Pfeil zeichnet der Port selbst
    -- (Pokegear:drawClock, cursor 19,1) → Pfeil am Ende weglassen
    local pg = type(pk) == "table" and pk["src/ui/gen2/Pokegear.lua"]
    for k, v in pairs(type(pg) == "table" and pg or {}) do
      if type(v) == "string" then pg[k] = v:gsub("\226\150\182$", "") end
    end
    -- Trenner, die der Port anders erwartet als die ROM sie schreibt (Rezept ersetzen = { [Prüfsumme] = { alt,
    -- neu } }): Ei-Texte der Statusseite (<NEXT> statt Zeilenwechsel), Kampfturm-Seiten (Leerzeile statt Absatz)
    for chk, e in pairs(type(rezept.ersetzen) == "table" and rezept.ersetzen or {}) do
      if type(p[chk]) == "string" and type(e) == "table" and type(e[1]) == "string" and type(e[2]) == "string" then
        local alt, neu = e[1], e[2]
        p[chk] = p[chk]:gsub(alt:gsub("%p", "%%%0"), (neu:gsub("%%", "%%%%")))
      end
    end
    daten.porttexte, daten.portkontexte = p, pk
  end

  -- Namenslisten und kurze Zeichenketten direkt aus der DE-ROM (fehlende Einträge bleiben still weg)
  local function listen(ex, rezept, m, daten)
    -- Kampfmenü: Spalte des Kastens und Spaltenabstand aus den DE-Menüköpfen (Rezept km2)
    if rezept.km2 then
      local km = {}
      for art, ort in pairs(rezept.km2) do
        local ok, wert = pcall(function()
          local md = ex.rom:word(ort[1], ort[2] + 5)
          return { x = ex.rom:byte(ort[1], ort[2] + 2), abstand = ex.rom:byte(ort[1], md + 2) }
        end)
        if ok then km[art] = wert end
      end
      daten.kampfmenue = km
    end
    -- Pokédex-Modi: zwei Zeilen Beschreibung je Modus (die DE-Fassung formuliert die erste Zeile je Modus anders)
    if rezept.dexmodi then
      local dm = {}
      for i, ort in ipairs(rezept.dexmodi) do
        local ok, t = pcall(G.romtext, ex, m.charmap, ort[1], ort[2], 1, 0, 0)
        if ok and t then dm[i] = t end
      end
      daten.dexmodi = dm
    end
    -- Radiosender: Namen aus der DE-ROM (Rezept sender, Station → Bank/Adresse)
    if rezept.sender then
      local s = {}
      for id, ort in pairs(rezept.sender) do
        local ok, t = pcall(G.romtext, ex, m.charmap, ort[1], ort[2], 1, 0, 0)
        if ok and t then s[id] = t end
      end
      daten.sender = s
    end
    -- Dekorationsnamen: DecorationNames der DE-ROM (26 @-Einträge), Zuordnung über die Prüfsummen der EN-Einträge
    if rezept.deko then
      local b, a, liste = rezept.deko[1], rezept.deko[2], {}
      for i = 1, #rezept.deko[3] do
        local ok, t, n = pcall(ex.rom.readString, ex.rom, b, a, m.charmap, 0x50, 40)
        if not ok then break end
        for chk in tostring(rezept.deko[3][i]):gmatch("[^|]+") do liste[chk] = t end
        a = a + n
      end
      daten.deko = liste
    end
    -- Namensvorschläge des Spielers (data/player_names.asm PlayerNameArray, Kristall auch FemalePlayerNameArray):
    -- fünf @-Zeichenketten, die erste ist der Menüpunkt für die eigene Eingabe
    if rezept.namen2 then
      daten.namen2 = {}
      for wer, ort in pairs(rezept.namen2) do
        local a, l = ort[2], {}
        for i = 1, 5 do
          local ok, t, n = pcall(ex.rom.readString, ex.rom, ort[1], a, m.charmap, 0x50, 12)
          if not ok or type(t) ~= "string" then break end
          l[i] = t
          a = a + n
        end
        if #l == 5 then
          daten.namen2[wer] = l
          -- danach (STATICMENU_PLACE_TITLE): Einrückung des Titels und der Titel selbst (DE-Gold/-Silber „ NAME “ ab
          -- Spalte 1, EN-Gold „NAME“ ab Spalte 2)
          local einr = ex.rom:byte(ort[1], a)
          local ok, t = pcall(ex.rom.readString, ex.rom, ort[1], a + 1, m.charmap, 0x50, 12)
          if einr <= 4 and ok and type(t) == "string" and t:match("%S") then
            daten.namen2.titel = { x = einr, text = t }
          end
        end
      end
    end
    -- Feste NPC-Namen (Rezept npcnamen): Telefonliste NonTrainerCallerNames (vier @-Namen nach „----------“, Kristall
    -- mit „:“) und der Name im Fang-Tutorial (CatchTutorial .Dude)
    if rezept.npcnamen then
      local nn, t = {}, rezept.npcnamen.telefon
      if type(t) == "table" then
        local a, tel = t[2], {}
        for i = 1, #t[3] do
          local ok, s, n = pcall(ex.rom.readString, ex.rom, t[1], a, m.charmap, 0x50, 20)
          if not ok or type(s) ~= "string" then break end
          if t[4] then s = s:gsub(":$", "") end
          tel[t[3][i]] = s
          a = a + n
        end
        nn.telefon = tel
      end
      local k = rezept.npcnamen.kumpel
      if type(k) == "table" then
        local ok, s = pcall(ex.rom.readString, ex.rom, k[1], k[2], m.charmap, 0x50, 12)
        if ok and type(s) == "string" and s ~= "" then nn.kumpel = { [k[3]] = s } end
      end
      daten.npcnamen = nn
    end
  end

  -- Skripttexte und Anzeige-Zeichenketten der Skripte unter dem EN-Schlüssel, den das Rezept zuordnet (g2t, g2s)
  local function skripte(ex, rezept, m, daten)
    local deText = daten.text or {}
    local skript = {}
    for en, de in pairs(rezept.g2t or {}) do
      local t = deText[de]
      if t == nil then
        local b, a = de:match("^(%x%x):(%x%x%x%x)$")
        if b then
          local ok, d = pcall(ex.decodeGen2Text, ex, tonumber(b, 16), tonumber(a, 16), m.charmap)
          if ok then t = d end
        end
      end
      if t ~= nil then skript[en] = t end
    end
    daten.text = nil
    daten.skripttext = skript
    local anzeige = {}
    for en, de in pairs(rezept.g2s or {}) do
      local befehle = daten.scripts and daten.scripts[de]
      if befehle then
        anzeige[en] = anzeige_von(befehle)
        -- Gold/Silber DE: wo die EN-ROM „getstring <Ortsname>“ hat, steht Befehl $A3 <Landmarke> <Puffer> (wie
        -- Kristalls getlandmarkname, den der Extraktor für Gold/Silber nicht kennt) – der Ort kommt dann aus der
        -- Landmarken-Tabelle
        for i, cmd in ipairs(befehle) do
          local b, a
          if type(cmd) == "table" and cmd.op == "unknown" and cmd.code == 0xA3 then
            b, a = tostring(cmd.source or ""):match("^ROM:(%x%x):(%x%x%x%x)$")
          end
          if b then
            -- source ist der Skriptanfang: die Befehle davor nach ihrer Länge (Opcodes, Gold/Silber) überspringen
            local bank, pos, okw = tonumber(b, 16), tonumber(a, 16), true
            for _ = 1, i - 1 do
              local okb, op = pcall(ex.rom.byte, ex.rom, bank, pos)
              local def = okb and Opcodes[op]
              if not (def and def.size) then okw = false break end
              pos = pos + 1 + def.size
            end
            local okb, op = pcall(ex.rom.byte, ex.rom, bank, pos)
            local okl, lm = pcall(ex.rom.byte, ex.rom, bank, pos + 1)
            if okw and okb and op == 0xA3 and okl and type(lm) == "number" then
              anzeige[en][i] = { op = "getstring", landmarke = lm }
            end
          end
        end
      end
    end
    daten.scripts = nil
    daten.skriptanzeige = anzeige
  end

  local function extrahieren(edition, rom, rezept, Z)
    local m = manifest(edition, rezept, Z)
    local ex = RomExtractorGen2.new(rom, m, nil, nil)
    local daten, bilder, fehler = {}, {}, {}
    ex.write = function(_, name, wert) if BEHALTEN[name] then daten[name] = wert end end
    ex.save = function(_, bild, rel) bilder[rel] = bild end
    ex.extractPokedex = pokedexDe
    local function stufe(name, ...)
      local ok, wert = pcall(ex[name], ex, ...)
      if not ok then fehler[#fehler + 1] = name .. ": " .. tostring(wert) end
      return ok and wert or nil
    end
    stufe("extractConstants")
    stufe("extractFont")
    stufe("extractTilesets")
    local maps = stufe("extractMaps")
    local std = stufe("extractStdScripts")
    if maps then stufe("extractScriptsAndText", maps, std) end
    stufe("extractText")
    local pokemon = stufe("extractPokemon")
    stufe("extractMoves")
    stufe("extractItems")
    stufe("extractTrainers")
    stufe("extractPokedex")
    stufe("extractLandmarks")
    stufe("extractIntro")
    stufe("extractMenuGfx")
    if edition == "crystal" then stufe("extractMobileGfx") end
    if pokemon then stufe("extractOakSpeech", pokemon) end
    stufe("extractTitle")
    stufe("extractCredits")
    stufe("extractDiploma")
    stufe("extractTrade")
    titel_streifen(bilder, rezept.titel_streifen)
    titel_hoch(bilder, rezept.titel_hoch)
    for rel, bild in pairs(bilder) do
      if not G.anders_als_en(rel, bild) then bilder[rel] = nil end
    end
    listen(ex, rezept, m, daten)
    porttexte(ex, rezept, m, daten, fehler)
    for _, l in ipairs(LESER) do
      if type(rezept[l.feld]) == "table" then
        local ok, wert = pcall(l.f, ex, rezept[l.feld], m.charmap)
        if ok then daten[l.feld] = wert else fehler[#fehler + 1] = l.was .. ": " .. tostring(wert) end
      end
    end
    -- ROM-Literale (Rezept pl): Menüwörter und Überschriften, die der Port fest einträgt
    daten.romliterale = G.romliterale_lesen(ex, rezept, m.charmap)
    skripte(ex, rezept, m, daten)
    -- Karten und Kachelsätze: nur Blöcke / Kollision (Wandwörter der Alph-Ruinen, Schilder, Poster)
    local karten = {}
    for id, k in pairs(daten.maps or {}) do
      if type(k) == "table" and k.blocks then karten[id] = { blocks = k.blocks } end
    end
    daten.maps = karten
    local saetze = {}
    for id, t in pairs(daten.tilesets or {}) do
      if type(t) == "table" and t.blocks then saetze[id] = { blocks = t.blocks, collision = t.collision } end
    end
    daten.tilesets = saetze
    return daten, bilder, fehler
  end

  -- ================================================================ 2. Übernehmen
  local function schluessel_artig(s)
    return type(s) == "string" and s:match("^%x%x:%x%x%x%x$") ~= nil
  end

  -- DE-Tabelle in die EN-Tabelle einmischen: nur Blätter, die es in EN gibt, vom selben Typ sind und sich
  -- unterscheiden; erlaubt(pfad, en, de) entscheidet je Feld (Anzeige ja, Adressen/Kennungen nein).
  local function einmischen(ziel, quelle, erlaubt, pfad, zaehler)
    if type(ziel) ~= "table" or type(quelle) ~= "table" then return end
    for k, v in pairs(quelle) do
      local alt = ziel[k]
      local p = pfad .. "." .. tostring(k)
      if type(v) == "table" and type(alt) == "table" then
        einmischen(alt, v, erlaubt, p, zaehler)
      elseif alt ~= nil and type(alt) == type(v) and alt ~= v and erlaubt(p, alt, v) then
        ziel[k] = v
        zaehler.n = zaehler.n + 1
      end
    end
  end

  local function nur_texte(_p, alt, neu)
    return type(neu) == "string" and not schluessel_artig(alt) and not schluessel_artig(neu)
  end

  local function alles(_p, alt, neu) return not schluessel_artig(alt) and not schluessel_artig(neu) end

  -- Ereignistabellen: Texte (Tauschdialoge, Spitznamen, OT, Stockwerke, Buena-Passwort, Icognito-Wörter) und die
  -- Anzeige-Zahlen dazu (Breite der Passwort-Spalten, Icognito-Buchstaben und Wandbreite); keine Adressen
  local function ereignis_erlaubt(p, alt, neu)
    if type(neu) == "string" then return nur_texte(p, alt, neu) end
    if p:match("[Aa]ddress$") or p:match("%.condition$") or p:match("%.bank$") then return false end
    return p:match("^%.unownWalls") ~= nil or p:match("^%.buenaPassword%.categories.*%.width$") ~= nil
  end

  -- Trainer: Namen, Klassennamen, Kampfturm-Sprüche (Texte) und die Kampfturm-Rohnamen (Bytes, aus denen der Port
  -- den Namen setzt)
  local function trainer_erlaubt(p, alt, neu)
    if type(neu) == "string" then return nur_texte(p, alt, neu) end
    return p:match("%.nameRaw%.%d+$") ~= nil
  end

  -- Vor dem Zusammenführen (Registries): Texte, Namen, Beschreibungen, Pokédex-Einträge
  local function registries(daten, bericht)
    local c = mod.content
    local n = 0
    for en, t in pairs(daten.skripttext or {}) do
      -- leerer DE-Text (Kristall: PokéCom-Center, „text_start / done“): die DE-ROM zeigt ein leeres Fenster, der Port
      -- zeigt für "" „...“ (src/script/gen2/Vm.lua showText) → ein Leerzeichen, das nichts zeichnet
      if t == "" then t = " " end
      c.text:override(en, t)
      n = n + 1
    end
    bericht.skripttexte = n
    n = 0
    for label, t in pairs(daten.rom_text or {}) do
      if type(t) == "string" then
        c.rom_text:override(label, t)
        n = n + 1
      end
    end
    bericht.texte = n
    n = 0
    local dex = daten.pokedex and daten.pokedex.entries or {}
    for id, p in pairs(daten.pokemon or {}) do
      if type(p) == "table" and type(p.name) == "string" then
        local eintrag = { name = p.name }
        local e = dex[id]
        if e then
          eintrag.dexEntry = { kind = e.kind, text = e.text, text2 = e.text2, heightM = e.heightM,
            weightKg = e.weightKg }
        end
        c.pokemon:patch(id, eintrag)
        n = n + 1
      end
    end
    bericht.pokemon = n
    for id, mv in pairs(daten.moves or {}) do
      if type(mv) == "table" and type(mv.name) == "string" then
        c.moves:patch(id, { name = mv.name, description = mv.description })
      end
    end
    local vm = type(daten.vm) == "table" and type(daten.vm.praefix) == "string" and daten.vm.praefix ~= ""
      and daten.vm.praefix
    for id, it in pairs(daten.items or {}) do
      if type(it) == "table" and type(it.name) == "string" then
        local name = it.name
        -- VM: der Port bildet den Namen aus seiner eigenen Kennung (tmLabel) → Präfix der DE-ROM davor
        local nr = vm and name == it.tmLabel and tostring(id):match("^HM_") and name:match("(%d+)$")
        if nr then name = vm .. nr end
        c.items:patch(id, { name = name, description = it.description })
      end
    end
  end

  -- Nach dem Zusammenführen (mods.loaded, data = Datensatz von Gold/Silber/Kristall): Tabellen ohne Registry
  local function tabellen(data, daten, bilder, bericht, schluessel)
    local z = { n = 0 }
    -- Startvorgabe der Namensvorschläge (field.boot.namePresets.player, OakSpeech namePresets): wie NamePick
    local boot = data.field and data.field.boot
    local n2 = daten.namen2
    if type(n2) == "table" and type(n2.m) == "table" and boot and type(boot.namePresets) == "table"
        and type(boot.namePresets.player) == "table" then
      local tab = boot.namePresets.player
      for i = #tab, 1, -1 do tab[i] = nil end
      for i = 2, #n2.m do tab[#tab + 1] = n2.m[i] end
      z.n = z.n + 1
    end
    einmischen(data.type_chart, daten.type_chart, nur_texte, "", z)
    einmischen(data.gen2Trainers, daten.trainers, trainer_erlaubt, "", z)
    einmischen(data.gen2Landmarks, daten.landmarks, nur_texte, "", z)
    einmischen(data.gen2EventTables, daten.events, ereignis_erlaubt, "", z)
    einmischen(data.gen2MenuGfx, daten.menu_gfx, alles, "", z)
    einmischen(data.gen2Tilesets, daten.tilesets, alles, "", z)
    -- Karten nur mit gleich vielen Blöcken: der Port verbreitert POKECENTER_2F um die Tür zum UNION-RAUM
    -- (src/world/gen2/UnionCenter2F.lua widen, vor den Mods); Blöcke in ROM-Breite verschöben dort jede Zeile
    -- (Tresen mit Loch, Treppe mitten im Raum).  Die DE-ROM hat dieselbe Karte wie die EN-ROM.
    local karten = {}
    for id, k in pairs(daten.maps or {}) do
      local p = type(data.gen2Maps) == "table" and data.gen2Maps[id]
      if type(p) == "table" and type(p.blocks) == "table" and type(k.blocks) == "table" and #p.blocks == #k.blocks then
        karten[id] = k
      end
    end
    einmischen(data.gen2Maps, karten, alles, "", z)
    -- Radiosender (Registry radio_channels → data.gen2RadioChannels[station].name, Pokegear:stationName)
    local rc = data.gen2RadioChannels
    if type(rc) == "table" and type(daten.sender) == "table" then
      for id, name in pairs(daten.sender) do
        if type(rc[id]) == "table" and type(name) == "string" and name ~= "" then rc[id].name = name end
      end
    end
    -- Dekorationen: Grundnamen (Farben, Pflanzen, Konsolen, Trophäen, Kategorien) aus der DE-ROM; Poster/Puppen/
    -- Riesenpuppen (Typ 4–6) führen dort eine Arten-Kennung, die Decorations.name über den Pokémon-Namen auflöst
    local dk = data.gen2Decorations
    if type(dk) == "table" and type(daten.deko) == "table" then
      for _, e in pairs(dk) do
        if type(e) == "table" and type(e.name) == "string" and not (e.type == 4 or e.type == 5 or e.type == 6) then
          local de = daten.deko[G.pruefsumme(e.name)]
          if type(de) == "string" and de ~= "" then e.name = de; z.n = z.n + 1 end
        elseif type(e) == "table" and type(e.name) == "string" then
          -- GetDecorationName → GetPokemonName: kein Aufrufer des Ports reicht monName herein, also hier der
          -- (schon deutsche) Artname aus data.pokemon
          local art = data.pokemon and data.pokemon[e.name]
          if type(art) == "table" and type(art.name) == "string" and art.name ~= "" then
            e.name = art.name; z.n = z.n + 1
          end
        end
      end
    end
    -- Pokédex-Sortierung „ABC“ nach den deutschen Namen (Reihenfolge der DE-ROM)
    local dex = data.gen2Pokedex
    if dex and daten.pokedex and daten.pokedex.alphabeticalOrder then
      dex.alphabeticalOrder = daten.pokedex.alphabeticalOrder
    end
    -- Zeichensatz: deutsche Codes (die Glyphen liefert das Schriftbild der DE-ROM unten)
    if data.font and daten.font and daten.font.charmap then data.font.charmap = daten.font.charmap end
    -- Menüs, stringtotext und Briefe in Skripten (gleiche Befehlsnummer, gleicher Befehl)
    local skripte_en = data.gen2Scripts or {}
    local landmarke_nach_nummer = {}
    for _, l in pairs(data.gen2Landmarks and data.gen2Landmarks.landmarks or {}) do
      if type(l) == "table" and type(l.index) == "number" and type(l.name) == "string" then
        landmarke_nach_nummer[l.index] = l.name
      end
    end
    for en, teile in pairs(daten.skriptanzeige or {}) do
      local befehle = skripte_en[en]
      if befehle then
        for i, t in pairs(teile) do
          local cmd = befehle[tonumber(i)]
          if type(cmd) == "table" and cmd.op == t.op then
            if t.menu and cmd.menu then
              for k, v in pairs(t.menu) do
                if k ~= "key" then cmd.menu[k] = v end
              end
              z.n = z.n + 1
            end
            if t.string and cmd.string then cmd.string = t.string end
            if t.landmarke and cmd.string then
              -- Der Ortsname trägt <BSP> (Port: Zeilenumbruch); im Text druckt ihn die DE-ROM als Leerzeichen
              -- (Bank 0 PlaceNextChar 00:100E: cp $1F / jr nz / ld a,$7F)
              local name = landmarke_nach_nummer[t.landmarke]
              if name then cmd.string = (name:gsub("\n", " ")); z.n = z.n + 1 end
            end
            if t.mail and cmd.mail then cmd.mail.message = t.mail.message end
          end
        end
      end
    end
    bericht.felder = z.n
    bericht.bilder = G.bilder_einhaengen(bilder, schluessel, { data.font, data.gen2MenuGfx, data.gen2Intro,
      data.gen2Credits, data.gen2Diploma, data.gen2Trade, data.gen2Tilesets })
  end

  -- Spielobjekt (game.ready): Eichs Rede und das Titelbild halten eigene Kopien der Daten
  local function spielobjekt(game, daten)
    if type(game.oakSpeechData) == "table" then
      einmischen(game.oakSpeechData, daten.oak_speech, nur_texte, "", { n = 0 })
    end
    if type(game.titleData) == "table" then
      einmischen(game.titleData, daten.title, alles, "", { n = 0 })
    end
  end

  -- ================================================================ 3. Haken: Texte und Platzhalter

  -- Platzhalter-Reihenfolge: Der Port füllt {STRBUF}/{NUM} der Reihe nach mit den Werten in englischer
  -- Reihenfolge (z. B. HeldItemMenu: Meldung beim Tauschen des getragenen Items, drei Puffer).  Wo der deutsche Text
  -- die Puffer anders ordnet (Rezept pf), werden die Werte für dieses Label umgestellt.
  -- zusatz[label]() liefert einen Wert, den der deutsche Text zusätzlich nennt (Verkaufen: die Menge); er steht hinter
  -- den Werten des Ports und wird über die Reihenfolge im Rezept an seine Stelle gesetzt.
  local function puffer_einhaengen(pf, zusatz)
    if type(pf) ~= "table" or not next(pf) then return end
    local CommonText = require("src.core.gen2.CommonText")
    local folge_von = setmetatable({}, { __mode = "k" })
    local label_von = setmetatable({}, { __mode = "k" })
    local fill = CommonText.fill
    CommonText.fill = function(pages, values)
      local folge = pages and folge_von[pages]
      if folge and type(values) == "table" then
        local extra = zusatz and zusatz[label_von[pages]]
        if extra then
          local mit = {}
          for k, v in pairs(values) do mit[k] = v end
          mit[#values + 1] = extra()
          values = mit
        end
        local neu = {}
        for k, i in ipairs(folge) do neu[k] = values[i + 1] end
        for key, v in pairs(values) do
          if type(key) ~= "number" then neu[key] = v end
        end
        values = neu
      end
      return fill(pages, values)
    end
    local of = CommonText.of
    CommonText.of = function(text, label, values)
      if not pf[label] then return of(text, label, values) end
      local pages = CommonText.pages(CommonText.get(text, label))
      if not pages then return nil end
      folge_von[pages] = pf[label]
      label_von[pages] = label
      if values then return CommonText.fill(pages, values) end
      return pages
    end
  end

  -- Verkaufen im Laden (MartMenu:completeSale → sellText.bought(Name, Preis)): der DE-Text _MartBoughtText nennt
  -- auch die Menge („Erhält ¥{NUM} für / {NUM} x {STRBUF}.“), der Port gibt sie nicht mit → während des Verkaufs die
  -- Menge bereithalten, puffer_einhaengen setzt sie über die Rezept-Reihenfolge (pf) an ihre Stelle
  local verkauf_menge
  local function verkauf_einhaengen()
    local okm, MartMenu = G.port_modul("src.ui.gen2.MartMenu")
    if not okm or type(MartMenu) ~= "table" or type(MartMenu.completeSale) ~= "function" then return end
    local alt = MartMenu.completeSale
    MartMenu.completeSale = function(self, ...)
      verkauf_menge = self.qty
      return danach(function() verkauf_menge = nil end, alt, self, ...)
    end
  end

  -- PC-Item-Ablage (ItemPcMenu:askQuantity): die Rückfrage steht als feste Zeilen im Fenster, getrennt nur an „\n“;
  -- der DE-Text „Wie viele / {STRBUF}\vwegwerfen?“ rollt im Original eine Zeile weiter (\v), stehen bleiben die
  -- letzten zwei Zeilen („GEGENGIFT / wegwerfen?“) → dieselben zwei Zeilen zeigen statt einer überlangen
  local function pc_frage_einhaengen()
    local okp, ItemPcMenu = G.port_modul("src.ui.gen2.ItemPcMenu")
    if not okp or type(ItemPcMenu) ~= "table" or type(ItemPcMenu.askQuantity) ~= "function" then return end
    local alt = ItemPcMenu.askQuantity
    ItemPcMenu.askQuantity = function(self, max, prompt, ...)
      if type(prompt) == "table" then
        local text = table.concat(prompt, "\n")
        if text:find("[\v\f]") then
          text = text:gsub("^.*\f", "")
          local zeilen = {}
          for z in (text:gsub("\v", "\n") .. "\n"):gmatch("(.-)\n") do zeilen[#zeilen + 1] = z end
          prompt = { zeilen[#zeilen - 1], zeilen[#zeilen] }
          if #zeilen < 2 then prompt = { zeilen[1] } end
        end
      end
      return alt(self, max, prompt, ...)
    end
  end

  -- STACHLER: der Port meldet die gelegten Stachler ohne Ziel („Spikes were scattered all around!“, src/battle/gen2/
  -- Battle.lua EFFECT_SPIKES – SpikesText hat englisch drei Zeilen mit <TARGET>, das Meldungsfenster des Ports nur
  -- zwei); die DE-ROM schreibt SpikesText zweizeilig „STACHLER umgibt⏎<TARGET>!“ → diese Meldung mit dem Namen der
  -- Seite, auf der die Stachler gerade neu liegen.  Battle:emit ist die einzige Stelle, die das Ereignis sieht.
  local function stachler_einhaengen(vorlage)
    if type(vorlage) ~= "string" or not vorlage:find("{TARGET}", 1, true) then return end
    local okb, Battle = G.port_modul("src.battle.gen2.Battle")
    if not okb or type(Battle) ~= "table" or type(Battle.emit) ~= "function"
        or type(Battle.battlerName) ~= "function" then
      return
    end
    local Strings = require("src.core.Strings")
    vorlage = G.ohne_ende(vorlage)
    local en
    local alt = Battle.emit
    Battle.emit = function(self, ev, ...)
      pcall(function()
        local sp = type(self) == "table" and rawget(self, "spikes")
        if type(sp) ~= "table" then return end
        local vorher = rawget(self, "__dg_stachler") or {}
        if type(ev) == "table" and ev.kind == "message" and type(ev.text) == "string" then
          en = en or Strings("Spikes were scattered all around!")
          if ev.text == en then
            for _, seite in ipairs({ "player", "enemy" }) do
              if sp[seite] and not vorher[seite] then
                local name = self:battlerName(seite == "player" and self.player or self.enemy)
                if type(name) == "string" then
                  ev.text = (vorlage:gsub("{TARGET}", function() return name end))
                end
                break
              end
            end
          end
        end
        rawset(self, "__dg_stachler", { player = sp.player, enemy = sp.enemy })
      end)
      return alt(self, ev, ...)
    end
  end

  -- Niederlage: die ROM zeigt nach dem letzten K.O. _WhitedOutText („<PLAYER> hat kein / kampffähiges / POKéMON
  -- mehr!“, dann „<PLAYER> fällt / in Ohnmacht!“; Script_BattleWhiteout, engine/events/whiteout.asm), auch im
  -- Käferwettbewerb vor der Wertung; nach einem Kampf, den man verlieren darf (BATTLETYPE_CANLOSE), und im Duellturm
  -- nur den Text des Trainers (LostBattle, engine/battle/core.asm).  Der Port meldet stattdessen immer eine Zeile
  -- („You have no more POKéMON!“, src/battle/gen2/Battle.lua lostBattle) → diese erste Meldung von lostBattle
  -- ersetzen bzw. weglassen.  Als „win-text“, damit BattleState den Spielernamen einsetzt (TextBox.substitute) und
  -- die Seiten bis A stehen.  Im Linkkampf (ROM: LostAgainstText) bleibt die Zeile, mit der ersten Seite.
  local function niederlage_einhaengen(weiss)
    if type(weiss) ~= "string" then return end
    local okb, Battle = G.port_modul("src.battle.gen2.Battle")
    if not okb or type(Battle) ~= "table" or type(Battle.lostBattle) ~= "function"
        or type(Battle.emit) ~= "function" then
      return
    end
    weiss = G.ohne_ende(weiss)
    local erste = weiss:match("^(.-)\f") or weiss
    local offen = setmetatable({}, { __mode = "k" })
    local alt_emit, alt_lost = Battle.emit, Battle.lostBattle
    Battle.emit = function(self, ev, ...)
      if offen[self] and type(ev) == "table" and ev.kind == "message" then
        offen[self] = nil
        if self.linkBattle then
          ev = { kind = "win-text", text = erste }
        elseif self.battleType == Battle.BATTLETYPE_CANLOSE or self.inBattleTowerBattle then
          return
        else
          ev = { kind = "win-text", text = weiss, grau = true }
        end
      end
      return alt_emit(self, ev, ...)
    end
    Battle.lostBattle = function(self, ...)
      offen[self] = true
      return danach(function() offen[self] = nil end, alt_lost, self, ...)
    end
    -- Mit dieser Zeile schaltet LostBattle (.not_canlose) auf SCGB_BATTLE_GRAYSCALE: die Bilder werden grau.  Der Port
    -- kennt Grau nur für das Hereingleiten (BattleState:introGrayscale, Palettes.BLACKOUT) → ab diesem Ereignis
    -- dieselbe Abfrage bejahen (die Statusleisten behalten ihre Farbe)
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    if not okb or type(BS) ~= "table" or type(BS.advanceQueue) ~= "function"
        or type(BS.introGrayscale) ~= "function" then
      return
    end
    local grau = setmetatable({}, { __mode = "k" })
    local alt_queue, alt_grau = BS.advanceQueue, BS.introGrayscale
    BS.advanceQueue = function(self, ...)
      local e = type(self.queue) == "table" and self.queue[1]
      if type(e) == "table" and e.grau then grau[self] = true end
      return alt_queue(self, ...)
    end
    BS.introGrayscale = function(self, ...)
      if grau[self] then return true end
      return alt_grau(self, ...)
    end
    -- SCGB_BATTLE_GRAYSCALE legt dieselbe graue Palette auch über die Statusleisten (KP-Balken, „KP:“, EP-Balken,
    -- Ball-Anzeige); der Port zeichnet sie mit den festen Paletten (src/ui/gen2/BattleHud.lua barColors, expColors,
    -- ballColors) → solange das Kampfbild grau ist, diese Farben durch das Grau des Hereingleitens ersetzen
    local okh, Hud = G.port_modul("src.ui.gen2.BattleHud")
    local okp, Pal = G.port_modul("src.world.gen2.Palettes")
    if not (okh and type(Hud) == "table" and okp and type(Pal) == "table" and type(Pal.BLACKOUT) == "table"
        and type(BS.drawHud) == "function") then
      return
    end
    local im_grau = false
    local alt_draw = BS.drawHud
    BS.drawHud = function(self, ...)
      im_grau = grau[self] == true
      return danach(function() im_grau = false end, alt_draw, self, ...)
    end
    for _, name in ipairs({ "barColors", "expColors", "ballColors" }) do
      local alt = Hud[name]
      if type(alt) == "function" then
        Hud[name] = function(self, ...)
          if not im_grau then return alt(self, ...) end
          local b = Pal.BLACKOUT
          return { b[1], b[2], b[3], b[4] }
        end
      end
    end
  end

  -- Ortsnamen im Text: die Ortsdaten tragen die Umbrüche der PokéCom-Karte.  <BSP> ($1F) ist im Port „\n“
  -- (RomExtractorGen2 extractLandmarks); im Text druckt die ROM $1F als Leerzeichen (PlaceString) – sonst steht auf
  -- den Arena-Statuen „DUKATIA⏎CITY⏎POKéMON ARENA“ und es bleibt „CITY / POKéMON ARENA“ (getcurlandmarkname,
  -- GymStatue_CityGymText).  Die DE-ROM hat dazu die Trennstelle $1E („DRACHEN<$1E>HÖHLE“): im Text nichts, auf der
  -- Karte „-“ und Umbruch ($1D, TownMap_ConvertLineBreakCharacters); der Port kennt $1E nicht („<TTE>“ im
  -- EN-Zeichensatz) → für die Karte „-⏎“ in die Ortsdaten.  World:landmarkName (Ortsschild, Skripttexte) liefert den
  -- Namen wie die ROM im Text.
  local function ortsnamen_einhaengen(lm)
    local text = {}
    for _, e in pairs(type(lm) == "table" and type(lm.landmarks) == "table" and lm.landmarks or {}) do
      if type(e) == "table" and type(e.name) == "string" and e.name:find("<TTE>", 1, true) then
        local karte = e.name:gsub("<TTE>", "-\n")
        text[karte] = (e.name:gsub("<TTE>", ""):gsub("\n", " "))
        e.name = karte
      end
    end
    local okw, World = G.port_modul("src.world.gen2.World")
    if not okw or type(World) ~= "table" or type(World.landmarkName) ~= "function" then return end
    local alt = World.landmarkName
    World.landmarkName = function(...)
      local name = alt(...)
      if type(name) ~= "string" then return name end
      return text[name] or (name:gsub("\n", " "))
    end
  end

  -- Radio (PROF. EICHs POKéMON-TALK, POKéDEX-Show): der Port setzt den Artschlüssel aus den Begegnungs- und
  -- Pokémon-Tabellen in die Zeile („EICH: WEEPINBELL“; src/ui/gen2/Pokegear.lua OAKS_POKEMON_TALK_4/_7,
  -- POKEDEX_SHOW), die ROM den Namen (GetPokemonName) → Schlüssel der laufenden Art (vars.species) in der Zeile
  -- durch den Namen aus data.pokemon ersetzen (radioData reicht game.data als buenaData mit)
  local function radio_einhaengen()
    local okp, Pokegear = G.port_modul("src.ui.gen2.Pokegear")
    local Radio = okp and type(Pokegear) == "table" and Pokegear.Radio
    if type(Radio) ~= "table" or type(Radio.printLine) ~= "function" or type(Radio.nextLine) ~= "function" then
      return
    end
    local function name_einsetzen(self, text)
      local art = type(self.vars) == "table" and self.vars.species
      local pk = type(self.data) == "table" and type(self.data.buenaData) == "table" and self.data.buenaData.pokemon
      local e = type(art) == "string" and type(pk) == "table" and pk[art]
      if type(text) ~= "string" or type(e) ~= "table" or type(e.name) ~= "string" then return text end
      return (text:gsub(art:gsub("%p", "%%%0"), (e.name:gsub("%%", "%%%%"))))
    end
    for _, f in ipairs({ "printLine", "nextLine" }) do
      local alt = Radio[f]
      Radio[f] = function(self, text, ...) return alt(self, name_einsetzen(self, text), ...) end
    end
  end

  -- Pensionsleiter (Kristall): DayCareManIntroText setzt DAYCAREMAN_ACTIVE_F ohne es zu prüfen (DE-ROM ab $167A3),
  -- der Mann erzählt also nie von EIERN; nur die Pensionsdame prüft das Bit.  Der Port nimmt beim ersten Gespräch für
  -- beide den Eier-Text (src/ui/gen2/DayCareMenu.lua startIntro, Gold/Silber-Verhalten) → in Kristall beim Mann
  -- den normalen Text
  local function pension_einhaengen(edition)
    if edition ~= "crystal" then return end
    local okd, DC = G.port_modul("src.ui.gen2.DayCareMenu")
    if not okd or type(DC) ~= "table" or type(DC.startIntro) ~= "function" then return end
    local alt = DC.startIntro
    DC.startIntro = function(self, ...)
      local t = self.side ~= "lady" and type(self.TEXT) == "table" and self.TEXT
      if not (t and t.manIntro) then return alt(self, ...) end
      local ei = t.manIntroEgg
      t.manIntroEgg = t.manIntro
      return danach(function() t.manIntroEgg = ei end, alt, self, ...)
    end
  end

  -- Teamliste beim Abgeben (Pension, Tausch): die ROM zeigt dort statt KP-Zahl und KP-Balken das Geschlecht
  -- („♂…MÄNNL.“ an Spalte 12 der zweiten Zeile; PARTYMENUACTION_GIVE_MON, PlacePartyMonGender), der Port die normale
  -- Liste (src/ui/gen2/DayCareMenu.lua bzw. TradeMenu.lua openParty → Gen2PartyMenu) → Listen aus diesen beiden
  -- markieren und beim Zeichnen KP-Zahl (Spalte 13) und Balken durch das Geschlecht ersetzen
  local function teamgeschlecht_einhaengen(tg)
    if type(tg) ~= "table" then return end
    local okp, PM = G.port_modul("src.ui.gen2.PartyMenu")
    if not okp or type(PM) ~= "table" or type(PM.new) ~= "function" or type(PM.drawPanel) ~= "function"
        or type(PM.drawHpBar) ~= "function" then
      return
    end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local Breeding = require("src.core.gen2.Breeding")
    local abgeben = false
    local markiert = setmetatable({}, { __mode = "k" })
    for _, modul in ipairs({ "src.ui.gen2.DayCareMenu", "src.ui.gen2.TradeMenu" }) do
      local ok, M = G.port_modul(modul)
      if ok and type(M) == "table" and type(M.openParty) == "function" then
        local alt = M.openParty
        M.openParty = function(...)
          abgeben = true
          return danach(function() abgeben = false end, alt, ...)
        end
      end
    end
    local alt_new = PM.new
    PM.new = function(...)
      local self = alt_new(...)
      if abgeben and type(self) == "table" then markiert[self] = true end
      return self
    end
    local alt_draw = PM.drawPanel
    PM.drawPanel = function(self, ...)
      if not markiert[self] then return alt_draw(self, ...) end
      local pr, bar = Chrome.print, self.drawHpBar
      Chrome.print = function(text, tx, ty, ...)
        if tx == 13 then return end
        return pr(text, tx, ty, ...)
      end
      self.drawHpBar = function(s, mon, _tx, ty)
        local data = s.game and s.game.data
        local g = Breeding.genderOf(data, mon)
        local t = tg[g] or tg.unknown
        if t then pr(t, 12, ty) end
      end
      return danach(function() Chrome.print, self.drawHpBar = pr, nil end, alt_draw, self, ...)
    end
  end

  -- Hohes Gras nach dem Laden: in der ROM steht die Spielerfigur nach dem Betreten der Karte ganz über dem Gras, erst
  -- das Ende des ersten Schritts setzt IN_GRASS (SetTallGrassFlags); der Port setzt die Markierung schon beim Laden
  -- nach der Zelle (src/world/gen2/World.lua setMap) und verdeckt die Beine sofort → nach einem Kartenwechsel ohne
  -- laufenden Schritt (nicht „seamless“) die Markierung löschen
  local function gras_einhaengen()
    local okw, World = G.port_modul("src.world.gen2.World")
    if not okw or type(World) ~= "table" or type(World.setMap) ~= "function" then return end
    local alt = World.setMap
    World.setMap = function(self, mapId, cx, cy, facing, opts, ...)
      local erg = { alt(self, mapId, cx, cy, facing, opts, ...) }
      if not (type(opts) == "table" and opts.seamless) and type(self.player) == "table" then
        self.player.inGrass = false
      end
      return unpack(erg)
    end
  end

  -- Telefonanruf: beim Klingeln zeigt die ROM keinen Text (der Kasten mit dem Anrufer blinkt, RingTwice_StartCall),
  -- der Port setzt dafür eine eigene Seite „RING!…RING!… / <Anrufer>“ ein (src/core/gen2/PhoneRing.lua script,
  -- Zeile „rawtext“) → diese Zeile weglassen.  „Klick!“ endet in der ROM mit „done“ und steht nur, bis HangUp
  -- weiterläuft (HangUp_Wait20Frames); der Port wartet auf A (src/script/gen2/Vm.lua „hangup“) → 20 Frames halten,
  -- dann weiter.
  local function telefon_einhaengen()
    -- Klingeln: RingTwice_StartCall läuft zweimal durch .Ring – Phone_StartRinging (Ton, leerer Kasten oben), dann
    -- dreimal Phone_Wait20Frames mit dem Kasten abwechselnd mit Namen, leer, mit Namen (engine/phone/phone.asm).  Zu
    -- sehen ist jeder Wechsel erst mit dem Kopieren der Kachelkarte am Ende der nächsten 20 Frames
    -- (PhoneRing_CopyTilemapAtOnce), der Name am Ende des ersten Rings gar nicht (der zweite zeichnet sofort den
    -- leeren Kasten) – auf dem Schirm: leer 44, Name 22, leer 44, Name (gemessen an der DE-ROM, Bilder alle 4 Frames).
    -- Der Port zeigt den Kasten mit Namen durchgehend (src/core/gen2/PhoneRing.lua script: pause 60 zwischen den
    -- Ringen, src/ui/gen2/CallerBox.lua) → je Ring diese Schritte mit eigenen callasm-Zeilen, die den Namen zeigen
    -- bzw. verbergen; die Gesamtdauer bleibt gleich
    local anruf_blinken = function() end
    local okc, CallAsm = G.port_modul("src.script.gen2.CallAsm")
    local okb, CallerBox = G.port_modul("src.ui.gen2.CallerBox")
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local function name_zeigen(ctx, an)
      local states = ctx and ctx.game and ctx.game.stack and ctx.game.stack.states or {}
      for _, s in ipairs(states) do
        if getmetatable(s) == CallerBox then s.dgm_leer = not an end
      end
    end
    if okc and okb and type(CallAsm) == "table" and type(CallAsm.ALL) == "table" and type(CallerBox) == "table"
        and type(CallAsm.ALL.RingTwice_StartCall) == "function" and type(CallerBox.draw) == "function" then
      local ring = CallAsm.ALL.RingTwice_StartCall
      CallAsm.ALL.RingTwice_StartCall = function(ctx, ...)
        local erg = { ring(ctx, ...) }
        name_zeigen(ctx, false)
        return unpack(erg)
      end
      CallAsm.ALL.DGM_AnruferName = function(ctx) name_zeigen(ctx, true) end
      CallAsm.ALL.DGM_AnruferLeer = function(ctx) name_zeigen(ctx, false) end
      local alt_draw = CallerBox.draw
      CallerBox.draw = function(self, ...)
        if not self.dgm_leer then return alt_draw(self, ...) end
        Chrome.textbox(0, 0, 18, 2)
      end
      anruf_blinken = function(rows)
        local neu = {}
        for _, r in ipairs(rows) do
          local ring = type(r) == "table" and r.op == "callasm" and r.label == "RingTwice_StartCall"
          if not (type(r) == "table" and r.op == "pause" and r.frames == 60 and #neu > 0
              and neu[#neu].label == "DGM_AnruferLeer") then
            neu[#neu + 1] = r
          end
          if ring then
            -- Script_pause zählt 2 Frames je Einheit; ein Phone_Wait20Frames dauert mit dem Kopieren 22 Frames
            neu[#neu + 1] = { op = "pause", frames = 22 }
            neu[#neu + 1] = { op = "callasm", label = "DGM_AnruferName" }
            neu[#neu + 1] = { op = "pause", frames = 11 }
            neu[#neu + 1] = { op = "callasm", label = "DGM_AnruferLeer" }
          end
        end
        -- nach dem letzten Ring bleibt der Name stehen
        for i = #neu, 1, -1 do
          if type(neu[i]) == "table" and neu[i].label == "DGM_AnruferLeer" then table.remove(neu, i); break end
        end
        for i = 1, math.max(#rows, #neu) do rows[i] = neu[i] end
      end
    end
    local okr, PhoneRing = G.port_modul("src.core.gen2.PhoneRing")
    if okr and type(PhoneRing) == "table" and type(PhoneRing.script) == "function" then
      local alt = PhoneRing.script
      PhoneRing.script = function(...)
        local rows = alt(...)
        if type(rows) == "table" then
          for i = #rows, 1, -1 do
            if type(rows[i]) == "table" and rows[i].op == "rawtext" then table.remove(rows, i) end
          end
          anruf_blinken(rows)
        end
        return rows
      end
    end
    local okv, Vm = G.port_modul("src.script.gen2.Vm")
    if okv and type(Vm) == "table" and type(Vm.showRaw) == "function" then
      local Strings = require("src.core.Strings")
      local alt = Vm.showRaw
      Vm.showRaw = function(self, body, stay, hold, ...)
        if body == Strings("Click!") then return alt(self, body, true, 20, ...) end
        return alt(self, body, stay, hold, ...)
      end
    end
  end

  -- Frage nach JA/NEIN (Skriptbefehl yesorno): in der ROM verschwindet nur das Auswahlfenster, der Kasten mit der Frage
  -- bleibt stehen, bis der nächste Text ihn überschreibt oder closetext ihn schließt – während playsound/waitsfx
  -- dazwischen ist die Frage zu sehen (Radioturm-Quiz: SFX_ELEVATOR_END, 93 Frames).  Der Port nimmt den Kasten mit
  -- der Auswahl vom Stapel (src/render/TextBox.lua choice, src/world/gen2/World.lua askYesNo) → den Kasten nach der
  -- Wahl als stehenden Kasten (stayedTextBox) zurücklegen; der Port schließt ihn selbst beim nächsten Befehl, der
  -- keinen Kasten darunter duldet (Vm.lua STAYS_UNDER/closeStayed) und beim nächsten Text; endet das Skript vorher,
  -- räumt er sich selbst ab.
  -- Dazu der Tastenton der Wahl: in der ROM ist er nach den 15 Frames, die das Auswahlfenster stehen bleibt, vorbei;
  -- im Port ist er 16 Frames lang (Sfx_ReadText2, src/ui/ChoiceBox.lua Timing.YES_NO_ANSWER) und sperrt den nächsten
  -- Ton des Skripts (Sound.lua sfxPriorityGate: höherer Rang) → einen noch klingenden Tastenton bei der Wahl beenden
  local function frage_bleibt_einhaengen()
    local okw, World = G.port_modul("src.world.gen2.World")
    if not okw or type(World) ~= "table" or type(World.askYesNo) ~= "function" then return end
    local Sound = require("src.core.Sound")
    local klick
    local alt_play = Sound.play
    Sound.play = function(data, name, ...)
      local src = alt_play(data, name, ...)
      if name == "Press_AB" then klick = src end
      return src
    end
    local alt = World.askYesNo
    World.askYesNo = function(self, onChoose, ...)
      local stack = self.game and self.game.stack
      local box = self.stayedTextBox
      local weiter = function(yes)
        if klick then
          local ok, laeuft = pcall(klick.isPlaying, klick)
          if ok and laeuft then pcall(klick.stop, klick) end
          klick = nil
        end
        if box and stack and box.isTextBox and box.done and stack:top() ~= box then
          box.choice, box.stay, box.stayShown = nil, {}, true
          -- Endet das Skript ohne closetext, räumt die ROM den Kasten beim Skriptende ab; der Port tut das in
          -- World:update, das bei einem Kasten oben nicht läuft → der Kasten räumt sich dann selbst ab
          local world, alt_update = self, box.update
          box.update = function(b, ...)
            if world.stayedTextBox == b and not world:scriptRunning() then
              world.stayedTextBox, world.textbox = nil, nil
              if stack:top() == b then stack:pop() end
              return
            end
            return alt_update(b, ...)
          end
          stack:push(box)
          self.stayedTextBox, self.textbox = box, true
        end
        if onChoose then return onChoose(yes) end
      end
      local erg = { alt(self, weiter, ...) }
      if not box and stack then
        local top = stack:top()
        if type(top) == "table" and top.isTextBox and top.choice then box = top end
      end
      return unpack(erg)
    end
  end

  -- PC im Spielerhaus: „<PLAYER> schaltet den PC ein.“ steht in der ROM allein (_PlayersHousePC: PrintText, erst dann
  -- das Menü), der Port zeichnet das Menü schon darüber (src/ui/gen2/ItemPcMenu.lua new/drawPanel) → solange dieser
  -- erste Text steht, nur den Text zeichnen
  local function pc_einschalten_einhaengen()
    local oki, IPM = G.port_modul("src.ui.gen2.ItemPcMenu")
    if not oki or type(IPM) ~= "table" or type(IPM.new) ~= "function" or type(IPM.drawPanel) ~= "function"
        or type(IPM.drawBottomLines) ~= "function" then
      return
    end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local Typer = require("src.ui.gen2.Typer")
    local einschalten = setmetatable({}, { __mode = "k" })
    local alt_new, alt_draw = IPM.new, IPM.drawPanel
    IPM.new = function(...)
      local self = alt_new(...)
      if type(self) == "table" and self.house and self.message then einschalten[self] = self.message end
      return self
    end
    IPM.drawPanel = function(self, ...)
      local m = einschalten[self]
      if not (m and self.message == m) then
        einschalten[self] = nil
        return alt_draw(self, ...)
      end
      if self.isOpaque then Chrome.clear() end
      self:drawBottomLines(Typer.text(self, m.pages[m.page]))
      love.graphics.setColor(1, 1, 1, 1)
    end
  end

  -- Laden, Kauf: die ROM zieht das Geld ab und druckt „Hier, bitte. Dankeschön!“, das Geldfenster oben rechts wird erst
  -- mit der Liste danach neu gezeichnet (BuyMenuLoop) – solange der Satz steht, zeigt es den alten Betrag; der Port
  -- zeichnet es jedes Bild mit dem neuen (src/ui/gen2/MartMenu.lua completePurchase/drawMoneyBox) → für diese Meldung
  -- den Betrag von vor dem Kauf zeigen
  local function laden_geld_einhaengen()
    local okm, MM = G.port_modul("src.ui.gen2.MartMenu")
    if not okm or type(MM) ~= "table" or type(MM.completePurchase) ~= "function"
        or type(MM.drawMoneyBox) ~= "function" or type(MM.money) ~= "function" then
      return
    end
    local vorher = setmetatable({}, { __mode = "k" })
    local alt_kauf, alt_box = MM.completePurchase, MM.drawMoneyBox
    MM.completePurchase = function(self, ...)
      local geld = self:money()
      local erg = { alt_kauf(self, ...) }
      if self:money() ~= geld and self.message then vorher[self] = { msg = self.message, geld = geld } end
      return unpack(erg)
    end
    MM.drawMoneyBox = function(self, ...)
      local v = vorher[self]
      if not (v and self.message == v.msg) then
        vorher[self] = nil
        return alt_box(self, ...)
      end
      self.money = function() return v.geld end
      return danach(function() self.money = nil end, alt_box, self, ...)
    end
  end

  -- DVs der Trainer-Pokémon: die ROM nimmt sie je Trainerklasse aus TrainerClassDVs (GetTrainerDVs); davon hängen
  -- Geschlecht (z. B. Mistys ENTORON ♀), Werte und Schillern ab.  Der Port gibt allen 9/8/8/8 (src/world/gen2/
  -- Trainers.lua party) → beim Aufbau des Teams die DVs der Klasse aus der DE-ROM einsetzen
  local function trainer_dvs_einhaengen(dvs)
    if type(dvs) ~= "table" then return end
    local okt, Trainers = G.port_modul("src.world.gen2.Trainers")
    local okm, Mon = G.port_modul("src.battle.gen2.Mon")
    if not (okt and okm) or type(Trainers.party) ~= "function" or type(Mon.new) ~= "function" then return end
    local alt = Trainers.party
    Trainers.party = function(data, entry, ...)
      local klasse = type(entry) == "table" and type(entry.class) == "number" and dvs[entry.class]
      if not klasse then return alt(data, entry, ...) end
      local neu = Mon.new
      Mon.new = function(d, art, level, opts, ...)
        if type(opts) == "table" then
          opts.dvs = { attack = klasse.attack, defense = klasse.defense, speed = klasse.speed,
            special = klasse.special }
        end
        return neu(d, art, level, opts, ...)
      end
      return danach(function() Mon.new = neu end, alt, data, entry, ...)
    end
  end

  -- Pokémon-Namen der Spezialroutinen: mehrere Handler (src/script/gen2/Specials.lua nameMon, z. B. CheckFirstMonIsEgg
  -- am Käferwettbewerb) reichen der Welt-Routine monName die Art als Konstante („TOTODILE“) statt als Index; monName
  -- findet dazu nichts, und nameMon schreibt die englische Konstante in den Textpuffer → Konstante in den Namen der
  -- Pokémon-Tabelle übersetzen (dort steht der Name der DE-ROM)
  local function artname_einhaengen()
    local okw, World = G.port_modul("src.world.gen2.World")
    if not okw or type(World) ~= "table" or type(World.specialHooks) ~= "function" then return end
    local alt = World.specialHooks
    World.specialHooks = function(self, ...)
      local h = alt(self, ...)
      if type(h) == "table" and type(h.monName) == "function" then
        local mn = h.monName
        h.monName = function(art, ...)
          local r = mn(art, ...)
          if (r == nil or r == art) and type(art) == "string" then
            local data = type(self) == "table" and self.game and self.game.data
            local e = data and type(data.pokemon) == "table" and data.pokemon[art]
            if type(e) == "table" and type(e.name) == "string" then return e.name end
          end
          return r
        end
      end
      return h
    end
  end

  -- Skriptmenüs mit Port-Einträgen: Spezialroutinen bauen manche Menüs aus eigenen Quelltexten (Kristall-Duellturm
  -- src/script/gen2/specials/battle_tower.lua CHALLENGE_MENU_ROWS, Strings.source), das Skriptmenü
  -- (World:openScriptMenu → Gen2ScriptMenu) zeichnet die Einträge aber unübersetzt, weil Skriptmenüs sonst schon die
  -- Texte der ROM tragen → Einträge durch den Katalog schicken; Kastenmaße des Duellturm-Menüs aus dem MenuHeader der
  -- DE-ROM (daten.turmmenue, menu_coords y1 x1 y2 x2)
  local function skriptmenue_einhaengen(turm_kasten)
    local okw, World = G.port_modul("src.world.gen2.World")
    if not okw or type(World) ~= "table" or type(World.openScriptMenu) ~= "function" then return end
    local Strings = require("src.core.Strings")
    local alt = World.openScriptMenu
    World.openScriptMenu = function(self, header, ...)
      pcall(function()
        local items = type(header) == "table" and header.items
        if type(items) ~= "table" then return end
        local turm = items[1] == "Challenge"
        local neu = {}
        for i, it in ipairs(items) do
          if type(it) == "string" then
            local ok, t = pcall(Strings, it)
            neu[i] = (ok and type(t) == "string") and t or it
          else
            neu[i] = it
          end
        end
        local h = {}
        for k, v in pairs(header) do h[k] = v end
        h.items = neu
        if turm and type(turm_kasten) == "table" then
          h.top, h.left, h.bottom, h.right = turm_kasten[1], turm_kasten[2], turm_kasten[3], turm_kasten[4]
        end
        header = h
      end)
      return alt(self, header, ...)
    end
  end

  -- Duellturm, Level-Auswahl (Kristall, _BattleTowerRoomMenu): die DE-ROM gibt ihre Meldungen über die Textausgabe
  -- des Mobilteils aus – Buchstabe für Buchstabe, je Zeichen und Zeilenwechsel Textgeschwindigkeit + 1 Frames (in der
  -- DE-ROM gemessen: schnell 2, mittel 4, langsam 6; A/B gehalten 1; Tasten erst, wenn der Kasten steht), <CONT> mit ▼,
  -- Warten auf A/B und Rollen; erst danach erscheint der Auswahlkasten (leer nach 5, Inhalt nach 16 Frames; JA/NEIN
  -- nach 3 bzw. 6).  Die erste Meldung beginnt 42 Frames später als im Port, bis dahin steht noch der letzte Kasten
  -- („… hat das Spiel gesichert.“; der Port räumt ihn mit dem Menü sofort ab).  Der
  -- Port zeigt Meldung und Kasten sofort, schneidet die dritte Zeile von „Die KAMPFRAUM-/Herausforderung/abbrechen?“
  -- ab und blättert Hinweise nur an Leerzeilen (src/ui/gen2/BattleTowerMenu.lua update/drawPanel/refuse) → Meldungen
  -- hier wie in der ROM setzen; die Auswahl selbst (Level, Prüfungen, Rückfrage) bleibt die des Ports
  local function duellturm_einhaengen()
    -- „Möchtest du in einen KAMPFRAUM?“: writetext, setval, special Menu_ChallengeExplanationCancel – in der ROM
    -- steht das Menü 2 Frames nach dem letzten Zeichen über der Frage, ohne ▼ und ohne Tastendruck.  Der Port lässt
    -- einen Text nur vor yesorno stehen (src/script/gen2/Vm.lua textStays) und wartet sonst auf A → vor diesem Menü
    -- ebenso stehen lassen
    local okv, Vm = G.port_modul("src.script.gen2.Vm")
    if okv and type(Vm) == "table" and type(Vm.textStays) == "function" and type(Vm.specialName) == "function" then
      local alt_bleibt = Vm.textStays
      local STILL = { setval = true, writevar = true, loadvar = true, readvar = true }
      Vm.textStays = function(self, ...)
        if alt_bleibt(self, ...) then return true end
        local liste, i = self.cmdList, self.cmdIndex
        for n = (i or #(liste or {})) + 1, #(liste or {}) do
          local cmd = type(liste[n]) == "table" and liste[n] or {}
          if cmd.op == "special" then return self:specialName(cmd.id) == "Menu_ChallengeExplanationCancel" end
          if not STILL[cmd.op] then return false end
        end
        return false
      end
    end
    -- Überschreiben-Frage vor dem KAMPFRAUM (TryQuickSave → SaveTheGame_yesorno, `lb bc, 0, 7`): JA/NEIN steht in
    -- der DE-ROM links über dem Kasten (Spalten 0–6, Zeilen 9–13) wie beim Sichern im Startmenü; der Port nimmt das
    -- Fenster der Skripte (Theme.choiceBox, rechts) → für diese Frage umsetzen.  Nur im Duellturm: die Kabel-Club-
    -- Etage (dort ebenfalls TryQuickSave) ist ein Port-Zusatz und bleibt wie im Port
    local okw, World = G.port_modul("src.world.gen2.World")
    local _, Theme = G.port_modul("src.ui.Theme")
    local cb = type(Theme) == "table" and Theme.choiceBox
    if okw and type(World) == "table" and type(World.askYesNo) == "function" and type(cb) == "table" then
      local alt_frage = World.askYesNo
      World.askYesNo = function(self, onChoose, ...)
        local vm = self.vm
        local cmd = type(vm) == "table" and vm.cmdList and vm.cmdIndex and vm.cmdList[vm.cmdIndex]
        if not (type(cmd) == "table" and cmd.op == "special" and type(vm.specialName) == "function"
            and vm:specialName(cmd.id) == "TryQuickSave" and self.map and self.map.id == "BATTLE_TOWER_1F") then
          return alt_frage(self, onChoose, ...)
        end
        local x, y = cb.tx, cb.ty
        cb.tx, cb.ty = 0, 9
        return alt_frage(self, function(...)
          cb.tx, cb.ty = x, y
          if onChoose then return onChoose(...) end
        end, ...)
      end
    end
    local okb, BTM = G.port_modul("src.ui.gen2.BattleTowerMenu")
    if not okb or type(BTM) ~= "table" or type(BTM.new) ~= "function" or type(BTM.update) ~= "function"
        or type(BTM.drawPanel) ~= "function" or type(BTM.refuse) ~= "function" then
      return
    end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local Sound = require("src.core.Sound")
    local TextBox = require("src.render.TextBox")
    local VORLAUF, ROLLEN, SEITE, HALTEN, PFEIL_VOR = 42, 10, 20, 0x80, 3
    local KASTEN = { pick = { 5, 16 }, quit = { 3, 6 } }   -- Frames bis Kasten leer / mit Inhalt
    local TEMPO = { FAST = 1, MID = 3, SLOW = 5 }
    local zustand = setmetatable({}, { __mode = "k" })
    local alt_new, alt_update, alt_draw, alt_refuse = BTM.new, BTM.update, BTM.drawPanel, BTM.refuse
    -- Zeichenfolge der Meldung: Zeichen, "\n" (Zeilenwechsel), "\v" (<CONT>), "\f" (<PARA>; der Port trennt Seiten
    -- auch mit einer Leerzeile)
    local function neue_meldung(z, text)
      local folge = {}
      for c in tostring(text or ""):gsub("\n\n", "\f"):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        folge[#folge + 1] = c
      end
      z.m = { folge = folge, i = 0, zeilen = { "" }, takt = 0, warten = false, halten = 0, rollt = false, fertig = 0 }
    end
    BTM.new = function(...)
      local self = alt_new(...)
      if type(self) == "table" then
        local welt = self.game and self.game.world
        local vorher = welt and welt.lastText
        zustand[self] = { vor = VORLAUF,
          vorher = vorher and TextBox.new(self.game, vorher, nil, { instant = true, waitButton = false }) }
      end
      return self
    end
    -- Hinweis (Level zu hoch, Legendäre): der ganze Text statt der ersten Port-Seite
    BTM.refuse = function(self, text, ...)
      local erg = { alt_refuse(self, text, ...) }
      if zustand[self] then neue_meldung(zustand[self], text) end
      return unpack(erg)
    end
    -- ein Frame der Textausgabe; true, sobald die Meldung ganz steht
    local function tippen(self, m)
      local input = self.game and self.game.input
      if m.halten > 0 then
        m.halten = m.halten - 1
        return false
      end
      m.rollt = false
      if m.warten then
        m.warten = m.warten + 1
        if m.warten <= PFEIL_VOR or not (input and (input:wasPressed("a") or input:wasPressed("b"))) then
          return false
        end
        pcall(Sound.play, self.data, "Press_AB")
        if m.warten_auf == "\v" then
          m.zeilen, m.halten, m.rollt = { m.zeilen[#m.zeilen], "" }, ROLLEN, true
        else
          m.zeilen, m.halten = { "" }, SEITE
        end
        m.warten = false
        return false
      end
      if m.i >= #m.folge then return true end
      local opts = self.game and self.game.save and self.game.save.options
      local tempo = (TEMPO[opts and opts.textSpeed] or tonumber(opts and opts.textSpeed) or 3) + 1
      if input and input.isDown and (input:isDown("a") or input:isDown("b")) then tempo = 1 end
      m.takt = m.takt + 1
      if m.i > 0 and m.takt < tempo then return false end
      m.takt = 0
      m.i = m.i + 1
      local c = m.folge[m.i]
      if c == "\n" then
        m.zeilen[#m.zeilen + 1] = ""
      elseif c == "\v" or c == "\f" then
        m.warten, m.warten_auf = 0, c
      else
        m.zeilen[#m.zeilen] = m.zeilen[#m.zeilen] .. c
      end
      return false
    end
    BTM.update = function(self, ...)
      local z = zustand[self]
      if not z or self.done then return alt_update(self, ...) end
      if z.vor > 0 then
        z.vor = z.vor - 1
        if z.vor == 0 then neue_meldung(z, self.message) end
        return
      end
      if not tippen(self, z.m) then return end
      z.m.fertig = z.m.fertig + 1
      if self.phase == "message" then
        -- mobile_46.asm:3794-3816: der Hinweis steht $80 Frames, dann beginnt die Auswahl von vorn
        if z.m.fertig < HALTEN then return end
        self.phase, self.cursor, self.message = "pick", 1, z.frage or self.message
        return neue_meldung(z, self.message)
      end
      if self.phase == "pick" then z.frage = z.frage or self.message end
      local kasten = KASTEN[self.phase]
      if kasten and z.m.fertig < kasten[2] then return end
      local phase, text = self.phase, self.message
      local erg = { alt_update(self, ...) }
      if not self.done and self.phase ~= "message" and (self.phase ~= phase or self.message ~= text) then
        neue_meldung(z, self.message)
      end
      return unpack(erg)
    end
    BTM.drawPanel = function(self, ...)
      local z = zustand[self]
      if not z then return alt_draw(self, ...) end
      if z.vor > 0 then
        if z.vorher then z.vorher:draw() end
        return
      end
      local m, kasten = z.m, KASTEN[self.phase]
      local steht = m.i >= #m.folge and not m.warten and m.halten == 0
      if steht and kasten and m.fertig >= kasten[2] then
        -- Kasten mit Inhalt vom Port, der Text darüber von hier
        local text = self.message
        self.message = ""
        danach(function() self.message = text end, alt_draw, self, ...)
      else
        Chrome.textbox(0, 12, 18, 4)
        if steht and kasten and m.fertig >= kasten[1] then
          if self.phase == "pick" then Chrome.box(12, 7, 8, 5) else Chrome.box(14, 7, 6, 5) end
        end
      end
      -- TextScroll zweimal: die Zeile rückt je 5 Frames eine Kachelzeile hoch
      local n, hoch = #m.zeilen, (m.rollt and m.halten > ROLLEN / 2) and 1 or 0
      for k = math.max(1, n - 1), n do
        Chrome.print(m.zeilen[k], 1, (k == n and n > 1 and 16 or 14) + (m.rollt and k < n and hoch or 0))
      end
      if m.warten and m.warten > PFEIL_VOR and m.warten % 32 >= 16 then Chrome.print("\xe2\x96\xbc", 18, 16) end
      love.graphics.setColor(1, 1, 1, 1)
    end
  end

  -- Geben/Nehmen (src/ui/gen2/HeldItemMenu.lua): die Texte (_PokemonHoldItemText …) sucht der Port in den Skripttexten
  -- (game.world.text), wo diese Labels nie stehen – er fällt dann auf feste englische Zeilen zurück („Made KARNIMANI
  -- hold …“).  Die deutschen Texte liegen unter demselben Label in data.text (rom_text der DE-ROM) → von dort füllen
  local GEBEN_WERTE = {
    hold = function(mon, item) return { mon, item } end,
    notHolding = function(mon) return { mon } end,
    tookItem = function(item, mon) return { item, mon } end,
    askSwap = function(mon, item) return { mon, item } end,
    swapped = function(mon, old, new) return { mon, old, new } end,
  }
  local function geben_einhaengen()
    local okh, HIM = G.port_modul("src.ui.gen2.HeldItemMenu")
    if not okh or type(HIM) ~= "table" or type(HIM.new) ~= "function" or type(HIM.LABELS) ~= "table" then return end
    local CommonText = require("src.core.gen2.CommonText")
    local alt = HIM.new
    HIM.new = function(game, opts, ...)
      local self = alt(game, opts, ...)
      local dt = type(game) == "table" and type(game.data) == "table" and game.data.text
      if type(self) ~= "table" or type(self.TEXT) ~= "table" or type(dt) ~= "table" then return self end
      for key, label in pairs(HIM.LABELS) do
        if not CommonText.of(self.textData, label) and type(dt[label]) == "string" and dt[label] ~= "" then
          -- data.text ist nach Label geordnet, CommonText.of erwartet die Form der Skripttexte (labels → Schlüssel);
          -- über CommonText.of, damit die Platzhalter-Reihenfolge (Rezept pf) greift
          local liste = CommonText.of({ labels = { [label] = 1 }, dt[label] }, label)
          if liste then
            local werte = GEBEN_WERTE[key]
            if werte then
              self.TEXT[key] = function(...) return CommonText.fill(liste, werte(...)) end
            else
              self.TEXT[key] = liste
            end
          end
        end
      end
      return self
    end
  end

  -- EP-Balken über mehrere Level: Zwischenstufen setzt der Port als Literal „<Name> grew to level N!“ zusammen
  -- (BattleState:expLevelLine); nur die letzte Stufe trägt den Text der Level-Meldung.  Die Zwischenstufen nehmen
  -- dieselbe Vorlage, also den DE-ROM-Text.
  local function ep_level_einhaengen()
    local ok, BS = G.port_modul("src.ui.gen2.BattleState")
    if not ok or type(BS) ~= "table" or type(BS.expLevelLine) ~= "function" then return end
    local original = BS.expLevelLine
    BS.expLevelLine = function(self, anim, level, toLevel, ...)
      -- anim.line ist die deutsche Zeile der Zielstufe (Katalog/DE-ROM); für Zwischenstufen nur die Zahl tauschen
      -- (letztes Vorkommen der Zielstufe), so braucht der Mod keinen englischen Text
      if type(anim) == "table" and type(anim.line) == "string" and level ~= toLevel then
        local z = tostring(toLevel)
        local a, e
        local von = 1
        while true do
          local i, j = anim.line:find(z, von, true)
          if not i then break end
          a, e, von = i, j, j + 1
        end
        if a then return anim.line:sub(1, a - 1) .. tostring(level) .. anim.line:sub(e + 1) end
      end
      -- ohne Zeile: Vorlage der Level-Meldung aus dem Katalog per Prüfsumme (DE-ROM), Platzhalter %s/%d bzw. %n$
      local vorlage = level ~= toLevel and type(self.name) == "function" and G.katalog and G.katalog["~3472cb950014"]
      if type(vorlage) == "string" then
        local werte, n = { self:name(anim.mon), level }, 0
        return (vorlage:gsub("%%(%d*)%$?([sd])", function(i, _)
          n = n + 1
          return tostring(werte[tonumber(i) or n] or "")
        end))
      end
      return original(self, anim, level, toLevel, ...)
    end
  end

  -- Statuskürzel im Kampf-HUD (src/ui/gen2/BattleState.lua statusTag): ist der Status-Eintrag nach dem Laden der
  -- Mods eine Kopie (nicht mehr dieselbe Tabelle wie Battle.STATUSES), gibt der Port das Label roh zurück, ohne
  -- Strings() → hier nachholen (Katalog: DE-ROM SLF/BRT/PAR/GIF/GFR); Team und Status rufen Strings() selbst auf
  local function statuskuerzel_einhaengen()
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    if not okb or type(BS) ~= "table" or type(BS.statusTag) ~= "function" then return end
    local S = require("src.core.Strings")
    local alt = BS.statusTag
    BS.statusTag = function(...)
      local r = alt(...)
      if type(r) == "string" then return S(r) end
      return r
    end
  end

  -- Taschennamen in „… in die <TASCHE> gesteckt“ (src/script/gen2/Vm.lua POCKET_NAMES über Vm:pocketName): die
  -- Namen setzt der Port per Strings-Platzhalter ein, am Kodierpunkt ist das Wort nicht mehr allein → hier tauschen
  -- (ItemPocketNames der DE-ROM, Rezept pl)
  local function taschennamen_einhaengen()
    local okv, Vm = G.port_modul("src.script.gen2.Vm")
    if not okv or type(Vm) ~= "table" or type(Vm.pocketName) ~= "function" then return end
    local alt = Vm.pocketName
    Vm.pocketName = function(...)
      local en = alt(...)
      return type(en) == "string" and G.literale_global[G.pruefsumme(en)] or en
    end
  end

  -- Telefon (PokéCom-Liste, Anruffenster): die Namen der Nicht-Trainer führt der Port fest englisch
  -- (src/core/gen2/Phone.lua NON_TRAINER_NAMES und CONTACTS[n].name) → DE-ROM; Fang-Tutorial: Spielername im Kampf
  -- (src/core/gen2/CatchTutorial.lua DUDE_NAME) → DE-ROM
  local function npcnamen_einhaengen(nn, r)
    if type(nn) ~= "table" then return end
    local tel = nn.telefon
    local okp, Phone = G.port_modul("src.core.gen2.Phone")
    if okp and type(Phone) == "table" and type(tel) == "table" then
      local function de(en) return type(en) == "string" and tel[G.pruefsumme(en)] or nil end
      for i, en in pairs(type(Phone.NON_TRAINER_NAMES) == "table" and Phone.NON_TRAINER_NAMES or {}) do
        local d = de(en)
        if d then Phone.NON_TRAINER_NAMES[i] = d end
      end
      -- Kontaktzeilen: Phone.useRegistry legt die (englisch vorbelegten) phone_contacts-Zeilen beim Laden
      -- wieder darüber → nach jedem useRegistry erneut setzen
      local function zeilen()
        for _, c in pairs(type(Phone.CONTACTS) == "table" and Phone.CONTACTS or {}) do
          local d = type(c) == "table" and de(c.name)
          if d then c.name = d end
        end
      end
      zeilen()
      if type(Phone.useRegistry) == "function" and not Phone.__dg_namen then
        local alt_use = Phone.useRegistry
        Phone.__dg_namen = true
        Phone.useRegistry = function(data, ...)
          -- die Registry-Zeilen selbst (useExtracted legt sie über eine interne Funktion erneut darüber)
          pcall(function()
            for _, reg in pairs(type(data) == "table" and type(data.gen2PhoneContacts) == "table"
                and data.gen2PhoneContacts or {}) do
              local d = type(reg) == "table" and de(reg.name)
              if d then reg.name = d end
            end
          end)
          local erg = alt_use(data, ...)
          pcall(zeilen)
          return erg
        end
      end
    end
    -- Kristall: die Namen der ROM tragen den Doppelpunkt selbst („MAMA:“), der leere Platz „----------“ keinen;
    -- der Port hängt jedem Eintrag „:“ an (Pokegear:contactRow) → beim leeren Platz wieder weglassen
    local t = r and r.telefon
    local okg, Pokegear = G.port_modul("src.ui.gen2.Pokegear")
    if type(t) == "table" and t[4] and okg and type(Pokegear) == "table" and okp
        and type(Pokegear.contactRow) == "function" and type(Phone.contactName) == "function" then
      local alt_row = Pokegear.contactRow
      Pokegear.contactRow = function(self, id, ...)
        local zeile, klasse = alt_row(self, id, ...)
        local leer = type(Phone.NON_TRAINER_NAMES) == "table" and Phone.NON_TRAINER_NAMES[0]
        if type(zeile) == "string" and leer and Phone.contactName(id, self.trainers) == leer then
          zeile = zeile:gsub(":$", "")
        end
        return zeile, klasse
      end
    end
    local ku = nn.kumpel
    local okc, Tut = G.port_modul("src.core.gen2.CatchTutorial")
    if okc and type(Tut) == "table" and type(ku) == "table" then
      local d = ku[G.pruefsumme(tostring(Tut.DUDE_NAME))]
      if d then Tut.DUDE_NAME = d end
    end
  end

  -- ================================================================ 4. Haken: Fenster und Menüs wie in der DE-ROM

  -- JA/NEIN-Fenster (home/menu.asm _YesNoBox): die DE-Fassung macht es eine Kachel breiter und rückt das Standard-
  -- fenster (x 14) eine Spalte nach links, sonst ragt „NEIN“ hinaus.  Der Port hat die EN-Maße fest – im Theme
  -- (ChoiceBox der Skripte) und in den Menüs (Chrome-Kasten 6×5, JA/NEIN bei x+2, Cursor bei x+1).  Kasten umsetzen,
  -- Wörter und Cursor in seinen beiden Zeilen mitnehmen (Rezept ja_nein).
  -- Dazu Aufrufe mit eigener, in DE tieferer Lage: Sichern (SaveMenu/StartMenu, Kasten 0,7 – nur dort) und der
  -- Käferwettbewerb (ContestMenu:drawYesNo, Kasten 14,7 wie viele andere → nur während dieser Zeichenfunktion).
  local function ja_nein_einhaengen(jn)
    if type(jn) ~= "table" or not jn.de_w then return end
    local function lage(x) return x == jn.en_x and jn.de_x or x end
    local _, Theme = G.port_modul("src.ui.Theme")
    local cb = type(Theme) == "table" and Theme.choiceBox
    if type(cb) == "table" and cb.tw == jn.en_w then cb.tx, cb.tw = lage(cb.tx), jn.de_w end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local fenster   -- zuletzt gezeichnetes JA/NEIN-Fenster { x EN, x DE, y EN, y DE }
    local innen = false   -- print → printThrough, cursor → cursorThrough: nur einmal umsetzen
    local im_wettbewerb = false
    local pb = Chrome.paletteBox
    Chrome.paletteBox = function(tx, ty, tw, th, ...)
      if tw == jn.en_w and th == 5 then
        local l = jn.sichern
        if not (l and tx == l[1] and ty == l[2]) then l = im_wettbewerb and jn.wettbewerb or nil end
        if l and not (tx == l[1] and ty == l[2]) then l = nil end
        fenster = { tx, lage(l and l[3] or tx), ty, l and l[4] or ty }
        return pb(fenster[2], fenster[4], jn.de_w, th, ...)
      end
      fenster = nil
      return pb(tx, ty, tw, th, ...)
    end
    local function versetzt(tx, ty, abstand)
      if fenster and tx == fenster[1] + abstand and (ty == fenster[3] + 1 or ty == fenster[3] + 3) then
        return fenster[2] + abstand, ty + fenster[4] - fenster[3]
      end
      return tx, ty
    end
    if jn.wettbewerb then
      local okC, ContestMenu = G.port_modul("src.ui.gen2.ContestMenu")
      if okC and type(ContestMenu.drawYesNo) == "function" then
        local alt = ContestMenu.drawYesNo
        ContestMenu.drawYesNo = function(...)
          im_wettbewerb = true
          return danach(function() im_wettbewerb = false end, alt, ...)
        end
      end
    end
    local function einmal(f, ...)
      innen = true
      return danach(function() innen = false end, f, ...)
    end
    for _, name in ipairs({ "print", "printThrough" }) do
      local f = Chrome[name]
      Chrome[name] = function(text, tx, ty, ...)
        if innen then return f(text, tx, ty, ...) end
        local x, y = versetzt(tx, ty, 2)
        return einmal(f, text, x, y, ...)
      end
    end
    for _, name in ipairs({ "cursor", "cursorThrough" }) do
      local f = Chrome[name]
      Chrome[name] = function(tx, ty, ...)
        if innen then return f(tx, ty, ...) end
        local x, y = versetzt(tx, ty, 1)
        return einmal(f, x, y, ...)
      end
    end
  end

  -- Spielstand-Fenster (Hauptmenü WEITER, Sichern): die DE-Fassung setzt es weiter links und breiter (Platz für
  -- „SPIELZEIT“), die Zahlen bleiben an ihrer Stelle.  Während der Zeichenfunktion werden Rahmen und Beschriftungs-
  -- spalte umgesetzt (Rezept spielstand: Versatz/rechter Rand EN und DE aus _OffsetMenuHeader und dem MenuHeader).
  local function spielstand_einhaengen(ss)
    if type(ss) ~= "table" or not ss.de_x or ss.de_x == ss.en_x then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local links = ss.en_x - ss.de_x
    -- rechter Rand absolut: EN en_x + en_r, DE de_x + de_r → Breite wächst um die Differenz plus den Versatz
    local breiter = (ss.de_x + ss.de_r) - (ss.en_x + ss.en_r) + links
    local function umsetzen(f)
      return function(...)
        local box, print_ = Chrome.box, Chrome.print
        Chrome.box = function(x, y, w, h, ...)
          if x == ss.en_x then return box(x - links, y, w + breiter, h, ...) end
          return box(x, y, w, h, ...)
        end
        Chrome.print = function(text, x, y, ...)
          if x == ss.en_x + 1 then x = ss.de_x + 1 end
          return print_(text, x, y, ...)
        end
        return danach(function() Chrome.box, Chrome.print = box, print_ end, f, ...)
      end
    end
    local okS, SaveMenu = G.port_modul("src.ui.gen2.SaveMenu")
    if okS and type(SaveMenu.drawPanel) == "function" then SaveMenu.drawPanel = umsetzen(SaveMenu.drawPanel) end
    local okM, MainMenu = G.port_modul("src.ui.gen2.MainMenu")
    if okM and type(MainMenu.drawSavePanel) == "function" then
      MainMenu.drawSavePanel = umsetzen(MainMenu.drawSavePanel)
    end
  end

  -- Ohne POKéDEX keine POKéDEX-Zeile: die ROM zeigt sie im Spielstand-Fenster (Continue_LoadMenuHeader
  -- .MenuHeader_NoDex, Continue_DisplayPokedexNumCaught) und auf dem Trainerpass (TrainerCard_Page1_PrintDexCaught_
  -- GameTime) nur mit ENGINE_POKEDEX; der Port druckt Beschriftung und Zahl immer (src/ui/gen2/SaveMenu.lua drawPanel,
  -- MainMenu.lua drawSavePanel, TrainerCard.lua drawCard) → ohne POKéDEX alles in der Zeile der Beschriftung weglassen
  local ENGINE_POKEDEX = 11   -- constants/engine_flags.asm (src/core/gen2/FlagNames.lua)
  local function pokedex_zeile_einhaengen()
    local Strings = require("src.core.Strings")
    local function hat_pokedex(save)
      local e = type(save) == "table" and save.engineFlags
      return (type(e) == "table" and e[ENGINE_POKEDEX] == true) or (type(save) == "table" and save.pokedexReceived == true)
    end
    -- f(self, ...) mit druck = Name der Druckfunktion (Chrome.print bzw. self:print) → umhüllt
    local function ohne_zeile(f, tabelle, druck, methode)
      return function(self, ...)
        if hat_pokedex(self and self.save) then return f(self, ...) end
        local alt, zeile = tabelle[druck], nil
        local label = Strings("POKéDEX")
        tabelle[druck] = function(a, b, c, d, ...)
          -- Chrome.print(text, tx, ty, …) bzw. TrainerCard:print(self, text, tx, ty, …)
          local text, ty = a, c
          if methode then text, ty = b, d end
          if text == label then zeile = ty end
          if zeile ~= nil and ty == zeile then return end
          return alt(a, b, c, d, ...)
        end
        return danach(function() tabelle[druck] = alt end, f, self, ...)
      end
    end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local okS, SaveMenu = G.port_modul("src.ui.gen2.SaveMenu")
    if okS and type(SaveMenu.drawPanel) == "function" then
      SaveMenu.drawPanel = ohne_zeile(SaveMenu.drawPanel, Chrome, "print")
    end
    local okM, MainMenu = G.port_modul("src.ui.gen2.MainMenu")
    if okM and type(MainMenu.drawSavePanel) == "function" then
      MainMenu.drawSavePanel = ohne_zeile(MainMenu.drawSavePanel, Chrome, "print")
    end
    local okT, TC = G.port_modul("src.ui.gen2.TrainerCard")
    if okT and type(TC.drawCard) == "function" and type(TC.print) == "function" then
      TC.drawCard = ohne_zeile(TC.drawCard, TC, "print", true)
    end
  end

  -- Uhr-Kasten im Hauptmenü (WEITER): der Port zeichnet ihn für alle Editionen in der Kristall-Lage (Kasten 0,14
  -- 18×2, Tag 1,15, Zeit 4,16); Gold/Silber DE setzen ihn höher und schmaler (daten.uhr aus dem DE-Code)
  local function uhr_einhaengen(u)
    if type(u) ~= "table" or not u.w then return end
    local okm, MainMenu = G.port_modul("src.ui.gen2.MainMenu")
    if not okm or type(MainMenu) ~= "table" or type(MainMenu.drawClockBox) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local alt = MainMenu.drawClockBox
    MainMenu.drawClockBox = function(...)
      local tb, pr = Chrome.textbox, Chrome.print
      local n = 0
      Chrome.textbox = function(_x, _y, _w, _h, ...) return tb(u.x, u.y, u.w, u.h, ...) end
      Chrome.print = function(text, x, y, ...)
        n = n + 1
        local ziel = n == 1 and u.tag or u.zeit
        return pr(text, ziel[1], ziel[2], ...)
      end
      return danach(function() Chrome.textbox, Chrome.print = tb, pr end, alt, ...)
    end
  end

  -- Geschlechtswahl (Kristall, GenderSelect): der Port hat den EN-Kasten fest (menu_coords 6,4,12,9 → Kasten 6,4
  -- 7×6, Text ab Spalte 8, Cursor 7); der DE-Kasten ist breiter („MÄDCHEN“) → Kasten, Text und Cursor umsetzen
  local function geschlecht_einhaengen(m)
    if type(m) ~= "table" or not m.x1 then return end
    local okg, GS = G.port_modul("src.ui.gen2.GenderSelect")
    if not okg or type(GS) ~= "table" or type(GS.drawBody) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local dx = m.x1 - 6
    local alt = GS.drawBody
    GS.drawBody = function(...)
      local pb, pt, ct = Chrome.paletteBox, Chrome.printThrough, Chrome.cursorThrough
      Chrome.paletteBox = function(x, y, w, h, ...)
        if x == 6 and y == 4 and w == 7 and h == 6 then
          return pb(m.x1, m.y1, m.x2 - m.x1 + 1, m.y2 - m.y1 + 1, ...)
        end
        return pb(x, y, w, h, ...)
      end
      Chrome.printThrough = function(text, x, y, ...)
        if x == 8 and (y == 6 or y == 8) then x = x + dx end
        return pt(text, x, y, ...)
      end
      Chrome.cursorThrough = function(x, y, ...)
        if x == 7 and (y == 6 or y == 8) then x = x + dx end
        return ct(x, y, ...)
      end
      return danach(function() Chrome.paletteBox, Chrome.printThrough, Chrome.cursorThrough = pb, pt, ct end,
        alt, ...)
    end
    -- Nach der Wahl schließt die ROM das Auswahlfenster sofort (InitGender: VerticalMenu, CloseWindow, dann
    -- DelayFrames 10), die Frage bleibt allein stehen; der Port zeichnet das Fenster bis zum Ausblenden weiter
    -- (GenderSelect:choose setzt nur exit) → nach der Wahl gilt das Fenster als geschlossen.  Vor dem Ausblenden wartet
    -- die ROM dann noch die 8 Frames vom Anfang von InitClock (timeset.asm: DelayFrames 8 vor RotateFourPalettesLeft),
    -- die der Port weglässt (GenderSelect:leave blendet sofort aus) → so lange länger warten
    if type(GS.menuOpen) == "function" and type(GS.choose) == "function" then
      local alt_offen, alt_wahl = GS.menuOpen, GS.choose
      GS.menuOpen = function(self, ...)
        if self.chosen ~= nil then return false end
        return alt_offen(self, ...)
      end
      GS.choose = function(self, ...)
        local erg = { alt_wahl(self, ...) }
        if type(self.exit) == "number" then self.exit = self.exit + 8 end
        return unpack(erg)
      end
    end
  end

  -- Figuren am Kasten: steht ein Text- oder Menükasten, prüft die ROM jedes Objekt gegen die Kachelkarte
  -- (UpdateAllObjectsFrozen → CheckObjectCoveredByTextbox, map_objects.asm): liegt eine Kachel unter der Figur – 2 bzw.
  -- 3 Kacheln breit und hoch, je nachdem ob sie um mindestens eine halbe Kachel versetzt steht – im Bereich der
  -- Text- und Rahmenkacheln, wird die Figur ganz ausgeblendet (SetFacing_Standing), auch wenn sie den Kasten nur
  -- berührt.  Der Port zeichnet die Figuren unter dem Kasten weiter (src/world/gen2/World.lua drawPeople/
  -- drawPersonEntry) → solange über der Karte ein Zustand liegt, Figuren auslassen, deren Kacheln einen der Kästen
  -- des letzten Bildes (Font.drawBox) treffen.  Nur im Bild der ROM (160×144, faithfulRes); breitere Ansichten des
  -- Ports bleiben unverändert.
  local function figuren_am_kasten_einhaengen()
    local okw, World = G.port_modul("src.world.gen2.World")
    local okf, Font = G.port_modul("src.render.Font")
    if not (okw and okf and type(World) == "table" and type(Font) == "table" and type(Font.drawBox) == "function"
        and type(World.draw) == "function" and type(World.drawPersonEntry) == "function") then
      return
    end
    local neu, vorig = {}, {}
    local alt_box = Font.drawBox
    Font.drawBox = function(tx, ty, tw, th, ...)
      if #neu < 64 and type(tx) == "number" and type(ty) == "number" then neu[#neu + 1] = { tx, ty, tw or 0, th or 0 } end
      return alt_box(tx, ty, tw, th, ...)
    end
    local alt_welt = World.draw   -- einmal je Bild: Kästen des letzten Bildes übernehmen
    World.draw = function(self, ...)
      vorig, neu = neu, {}
      return alt_welt(self, ...)
    end
    local function verdeckt(kaesten, x, y, gross)
      local tx, ty = math.floor(x / 8), math.floor(y / 8)
      local w, h = (x % 8 < 4) and 2 or 3, (y % 8 < 4) and 2 or 3
      if gross then w, h = w + 2, h + 2 end   -- BIG_OBJECT_F: zwei Kacheln mehr in jede Richtung
      for _, k in ipairs(kaesten) do
        if tx < k[1] + k[3] and tx + w > k[1] and ty < k[2] + k[4] and ty + h > k[2] then return true end
      end
      return false
    end
    -- Bild der Figur (16×16, OAM 4 Pixel über der Objektlage) trifft einen Kasten
    local function beruehrt(kaesten, x, y)
      for _, k in ipairs(kaesten) do
        if x < (k[1] + k[3]) * 8 and x + 16 > k[1] * 8 and y - 4 < (k[2] + k[4]) * 8 and y + 12 > k[2] * 8 then
          return true
        end
      end
      return false
    end
    -- Figuren, die die ROM über den Kasten legt: CheckObjectCoveredByTextbox lässt eine Figur stehen, deren Kacheln
    -- frei sind, und ihr Bild liegt dann über dem Kasten (OAM ohne Prioritätsbit, die Kastenkacheln ohne BG-Priorität;
    -- in der DE-ROM gemessen: Duellturm, Kopf des Spielers über dem Rahmen von HERAUSFORDERUNG/ERKLÄRUNG/ABBRECHEN).
    -- Der Port zeichnet den Zustandsstapel über die Welt (src/core/Game2.lua drawScene: world:draw, dann
    -- stack:draw) → solche Figuren nach dem Stapel noch einmal zeichnen, mit der Lage aus dem Weltdurchgang
    local darueber = {}
    local alt_entry = World.drawPersonEntry
    World.drawPersonEntry = function(self, entry, ...)
      local stack = self.game and self.game.stack
      local e = type(entry) == "table" and entry.entity
      if #vorig > 0 and stack and stack.top and stack:top() ~= nil and self.viewW == 160 and self.viewH == 144
          and type(e) == "table" and self.camera then
        local x = math.floor((entry.ox or 0) + (e.px or 0) - self.camera.x)
        local y = math.floor((entry.oy or 0) + (e.py or 0) - self.camera.y)
        -- außerhalb des Bildes (Lage + OBJECT_SPRITE_Y_OFFSET ab 144 bzw. ab 160, Werte ab $F0 zählen als links/
        -- oben): die ROM blendet die Figur aus; der Port zeigt sonst den oberen Rand (4 Pixel) am unteren Bildrand
        local yb = y + (e.spriteYOffset or 0)
        if (yb >= 144 and yb < 240) or (x >= 160 and x < 240) then return end
        if verdeckt(vorig, x, y, e.bigObject) then return end
        if beruehrt(vorig, x, y) and #darueber < 16 then
          local G = love.graphics
          local x0, y0 = G.transformPoint(0, 0)
          local x1, y1 = G.transformPoint(1, 1)
          -- eigener Eintrag: drawPeople leert seine Einträge nach der Schleife (entity = nil), und Kristall zeichnet
          -- über entry.drawSprite (World.lua newPersonEntry)
          local eintrag = { entity = e, ox = entry.ox, oy = entry.oy, sx = entry.sx, sy = entry.sy, s = entry.s,
            py = entry.py, seq = entry.seq }
          eintrag.drawSprite = function(oamRow, lx, ly, ls)
            e:draw(lx or eintrag.sx, ly or eintrag.sy, ls or eintrag.s, oamRow)
          end
          darueber[#darueber + 1] = { welt = self, entity = e, x = x, y = y, args = { ... }, eintrag = eintrag,
            t = { x0, y0, x1 - x0, y1 - y0 }, pw = self.pixelW, ph = self.pixelH }
        end
      end
      return alt_entry(self, entry, ...)
    end
    local okg, Game2 = G.port_modul("src.core.Game2")
    if not (okg and type(Game2) == "table" and type(Game2.drawScene) == "function") then return end
    local alt_szene = Game2.drawScene
    Game2.drawScene = function(self, ...)
      darueber = {}
      local erg = { alt_szene(self, ...) }
      local liste = darueber
      darueber = {}
      if #liste == 0 or not self.frameWorldActive then return unpack(erg) end
      local G = love.graphics
      local leinwand = G.getCanvas()
      local ebene = self.fxUiDrawn and self.fxUiLayer
      if ebene then G.setCanvas(ebene) end
      for _, f in ipairs(liste) do
        -- nur, wenn der Kasten dieses Bildes die Figur weiter berührt und nicht verdeckt
        if beruehrt(neu, f.x, f.y) and not verdeckt(neu, f.x, f.y, f.entity.bigObject) then
          local welt = f.welt
          local pd, pw, ph = welt.pixelDrawing, welt.pixelW, welt.pixelH
          welt.pixelDrawing, welt.pixelW, welt.pixelH = true, f.pw, f.ph
          G.push()
          G.origin()
          G.translate(f.t[1], f.t[2])
          G.scale(f.t[3], f.t[4])
          pcall(alt_entry, welt, f.eintrag, unpack(f.args))
          G.pop()
          welt.pixelDrawing, welt.pixelW, welt.pixelH = pd, pw, ph
        end
      end
      if ebene then G.setCanvas(leinwand) end
      return unpack(erg)
    end
  end

  -- Reihenfolge der Figuren: die ROM legt die Figuren nach Prioritätsklasse und Objektplatz in den OAM (InitSprites,
  -- engine/overworld/map_objects.asm; der Spieler hat Platz 0), und im CGB-Modus liegt der kleinere OAM-Platz oben –
  -- überdecken sich zwei Figuren, ist der Spieler immer vorn (Rüpel in der Arena Azuria, der in den Spieler läuft).
  -- Der Port sortiert nach Y, bei gleichem Y die später gelistete Figur nach vorn (src/world/gen2/World.lua
  -- drawPeople/drawOrder) → beim Zeichnen nach Platz sortieren: Figuren in umgekehrter Listenfolge, der Spieler zuletzt.
  local function figurenfolge_einhaengen()
    local okw, World = G.port_modul("src.world.gen2.World")
    if not okw or type(World) ~= "table" or type(World.drawPeople) ~= "function"
        or type(World.drawPersonEntry) ~= "function" or type(World.drawEmote) ~= "function" then return end
    -- Die Sortierung ist lokal (drawOrder) → die Figuren eines Bildes sammeln und vor der Blase (drawEmote, gleich
    -- nach der Figurenschleife) in der Reihenfolge der ROM zeichnen; drawPeople löscht entry.entity nach der Schleife,
    -- daher Figur und Lage je Eintrag merken
    local alt_people, alt_entry, alt_emote = World.drawPeople, World.drawPersonEntry, World.drawEmote
    local sammeln
    local function zeichnen(self)
      local liste = sammeln
      sammeln = nil
      if not liste then return end
      local spieler = self.player
      table.sort(liste, function(a, b)
        local pa, pb = a.entity == spieler, b.entity == spieler
        if pa ~= pb then return pb end
        return a.seq > b.seq
      end)
      for _, e in ipairs(liste) do
        local entry = e.entry
        local vorher = entry.entity
        entry.entity, entry.sx, entry.sy, entry.s = e.entity, e.sx, e.sy, e.s
        pcall(alt_entry, self, entry, e.skala)
        entry.entity = vorher
      end
    end
    World.drawPeople = function(self, ...)
      sammeln = {}
      return danach(function() sammeln = nil end, alt_people, self, ...)
    end
    World.drawPersonEntry = function(self, entry, skala, ...)
      if not (sammeln and type(entry) == "table" and entry.entity) then return alt_entry(self, entry, skala, ...) end
      sammeln[#sammeln + 1] = { entry = entry, entity = entry.entity, sx = entry.sx, sy = entry.sy, s = entry.s,
        seq = entry.seq or 0, skala = skala }
    end
    World.drawEmote = function(self, ...)
      zeichnen(self)
      return alt_emote(self, ...)
    end
  end

  -- Skripttakt: diese Befehle laufen in der ROM länger als im Port (src/script/gen2/Vm.lua runCmd).
  --   opentext – Script_opentext → OpenText: ReanchorBGMap_NoOAMUpdate, dann SpeechTextbox, dann
  --     LoadFonts_NoOAMUpdate (home/window.asm): erst nach einigen Frames steht der Kasten, leer, und erst nach dem
  --     Laden des Zeichensatzes beginnt der Text; der Port öffnet nichts (opentext ist dort ohne Wirkung) und tippt
  --     sofort.  Gemessen am Item-Ball (Gold 023m, Kristall 015m; Bilder alle 4 Frames): Kasten nach 16 (Kristall
  --     12) Frames, leer 20 (Kristall 12) Frames → leeren stehenden Kasten zeigen und halten
  --     (World:holdStayedText „frames“; die nächste Textzeile übernimmt ihn wie die zweite Seite eines MapTextbox,
  --     World:showText).  Leerzeichen tippen und Übergabe kosten im Port schon etwa 8 Frames, darum hält der Mod
  --     8 Frames weniger (Item-Ball danach: Gold 226 / DE 225, Kristall 226 / DE 227 Frames).  Steht schon ein
  --     Kasten (opentext in einem scall nach einem Text, Silber 152), bleibt er stehen wie im Port: die DE-ROM
  --     zeigt dort keinen leeren Kasten.  Die Frames vor dem Kasten (ReanchorBGMap_NoOAMUpdate) kostet opentext
  --     nach jedem Befehl, nicht nur nach disappear (Leuchtturm Oliviana, Kristall 083, Gold/Silber 079).
  --     Kristall, je Befehl in der DE-ROM gemessen (Haken auf RunScriptCommand, jedes Frame gerendert; Rosalia 012,
  --     Mr. Pokémon 016, Leuchtturm 083, Drachenschrein 113, Azuria 154): gleich was davor lief (faceplayer,
  --     turnobject, applymovement, special, setevent), ist der Kasten 17 Frames nach opentext zu sehen, der erste
  --     Buchstabe nach 29 bis 32.  In wTilemap steht der Kasten schon nach 8 Frames, sichtbar wird er erst, wenn
  --     ReanchorBGMap_NoOAMUpdate das Fenster mit der Kopie der Karte (hWY 0) wieder wegnimmt → Kasten nach 17,
  --     leer 3 Frames.
  --   closetext – Script_closetext → CloseText lädt danach den Überwelt-Zeichensatz neu (LoadOverworldFont,
  --     engine/overworld/scripting.asm, home/text.asm): der Kasten ist nach wenigen Frames fort, das Skript geht aber
  --     erst etwa 20 Frames später weiter; der Port nimmt den Kasten sofort weg und macht sofort weiter
  --     (closeStayed).  Kristall überträgt vor CloseText noch Kachel- und Attributkarte (Script_closetext →
  --     HDMATransferTilemapAndAttrmap_Menu, Gold/Silber nur WaitBGMap): gemessen wie oben ist der Kasten noch 6
  --     bis 7 Frames zu sehen (A bis weg 7 bis 8 Frames), der nächste Befehl kommt nach 28 bis 30 Frames → in
  --     Kristall den Kasten 6 Frames halten, danach 23 Frames warten.
  --   cry – Script_cry → PlayMonCry (home/pokemon.asm) wartet mit WaitSFX das Ende des Rufs ab, auch ohne Kasten; der
  --     Port wartet nur über einem stehenden Kasten (Vm.lua holdStayed „cry“) → sonst auf das Ende warten wie waitsfx
  --     (Leuchtturm Oliviana 083: AMPHI ruft nach „AMPHI, wie geht es dir?“, erst danach blendet die ROM ab).
  --   special FadeOutToWhite/FadeInFromWhite/FadeOutToBlack/FadeInFromBlack – engine/tilesets/timeofday_pals.asm:
  --     vier Paletten-Stufen je 2 Frames (ConvertTimePals*HL), das Skript steht 8 Frames; der Port legt die Blende
  --     sofort (World:screenFade) und macht weiter → 8 Frames warten (Leuchtturm Oliviana, je Befehl gemessen:
  --     Kristall 083 und Gold 079 je 8 Frames).
  --   turnobject/faceplayer, closewindow (nur Kristall) – ApplyObjectFacing ruft ohne offenen Text
  --     (TEXT_STATE_F) .DisableTextTiles → LoadOverworldTilemap und dann UpdateSprites; Script_closewindow ruft
  --     CloseWindow und UpdateSprites.  Gemessen wie bei opentext: Drehen ohne Kasten 2 Frames (faceplayer 2 bis 3,
  --     im Port 1 Frame weniger angekommen), mit Kasten 0 bis 1; closewindow nach dem Skriptmenü 3 Frames
  --     (Drachenschrein); Gold/Silber drehen in 0 bis 1 Frames.  Der Port macht sofort weiter → so lange warten.
  --   showemote – ShowEmoteScript: loademote, applymovement .Show, pause (2 Frames je Einheit), applymovement .Hide;
  --     die Blase steht 2n + 2 Frames, danach wenige Frames ohne Blase.  Der Port zeigt sie n Frames und wartet 2n
  --     (World:showEmote, Vm:pauseFrames).  Kristall je Befehl gemessen (Azuria 154, showemote …, 15): vom Befehl
  --     bis zum nächsten 2n + 5 = 35 Frames (loademote 1, .Show 2, pause 30, .Hide 2) → danach 6 statt 2 Frames.
  -- Gemessen an der DE-ROM (Arena Azuria, Laden Mahagonia; Bilder alle 4 Frames) → über den Haken script.command je
  -- Befehl die fehlenden Frames anhängen und die Blase so lange stehen lassen wie in der ROM.
  local BLASE_NACH = { gold = 2, silver = 2, crystal = 6 }
  local SCHLIESSEN = { gold = { 0, 20 }, silver = { 0, 20 }, crystal = { 6, 23 } }   -- Kasten halten, danach warten
  local OEFFNEN = { gold = { 16, 12 }, silver = { 16, 12 }, crystal = { 17, 3 } }     -- vor dem Kasten, leer
  local kasten_halten = 0                               -- Frames Kasten bei closetext, von skripttakt_einhaengen
  local BLENDE_FRAMES = 8
  local BLENDE = { FadeOutToWhite = true, FadeInFromWhite = true, FadeOutToBlack = true, FadeInFromBlack = true }
  local NACH_BEFEHL = { crystal = { turnobject = 2, faceplayer = 3, closewindow = 3 } }   -- Frames danach
  local kasten_sichtbar = function() return false end   -- von kasten_bleibt_einhaengen gesetzt
  local kasten_steht = function() return false end      -- ebenso: stehender Kasten des Ports (stayedTextUp)
  local function skripttakt_einhaengen(edition)
    local vor_kasten, kasten_leer = unpack(OEFFNEN[edition] or OEFFNEN.gold)
    local okw, World = G.port_modul("src.world.gen2.World")
    if not (okw and type(World) == "table" and type(World.showEmote) == "function") then return end
    if not (mod and mod.hooks and type(mod.hooks.wrap) == "function") then return end
    local emote_n
    local alt_emote = World.showEmote
    World.showEmote = function(self, emote, object, frames, ...)
      if emote_n then frames = 2 * emote_n + 2 end
      return alt_emote(self, emote, object, frames, ...)
    end
    local schliessen_danach, nach_befehl = nil, NACH_BEFEHL[edition] or {}
    local blase_nach = BLASE_NACH[edition] or BLASE_NACH.gold
    kasten_halten, schliessen_danach = unpack(SCHLIESSEN[edition] or SCHLIESSEN.gold)
    mod.hooks:wrap("script.command", function(weiter, ctx, name, args, cmd, ...)
      if name == "showemote" then
        emote_n = type(cmd) == "table" and tonumber(cmd.frames or (cmd.args and cmd.args[3])) or 0
        local erg = { pcall(weiter, ctx, name, args, cmd, ...) }
        emote_n = nil
        if not erg[1] then error(erg[2], 0) end
        coroutine.yield({ kind = "wait", frames = blase_nach })
        return unpack(erg, 2)
      elseif name == "opentext" and not kasten_sichtbar() then
        coroutine.yield({ kind = "wait", frames = vor_kasten })
        coroutine.yield({ kind = "text", text = " ", stay = true })
        coroutine.yield({ kind = "stayed", hold = "frames", frames = kasten_leer })
        return weiter(ctx, name, args, cmd, ...)
      elseif name == "closetext" then
        -- der Kasten (Geist aus kasten_bleibt_einhaengen) steht noch, bis closetext darunter ihn abräumt
        if kasten_halten > 0 then coroutine.yield({ kind = "wait", frames = kasten_halten }) end
        local erg = { weiter(ctx, name, args, cmd, ...) }
        coroutine.yield({ kind = "wait", frames = schliessen_danach })
        return unpack(erg)
      elseif name == "cry" and not kasten_steht() then
        local erg = { weiter(ctx, name, args, cmd, ...) }
        coroutine.yield({ kind = "waitsfx" })
        return unpack(erg)
      elseif name == "special" then
        local erg = { weiter(ctx, name, args, cmd, ...) }
        local vm = type(ctx) == "table" and ctx.vm
        if vm and BLENDE[vm.lastSpecial] then coroutine.yield({ kind = "wait", frames = BLENDE_FRAMES }) end
        return unpack(erg)
      elseif nach_befehl[name] and (name == "closewindow" or not kasten_sichtbar()) then
        local erg = { weiter(ctx, name, args, cmd, ...) }
        coroutine.yield({ kind = "wait", frames = nach_befehl[name] })
        return unpack(erg)
      end
      return weiter(ctx, name, args, cmd, ...)
    end)
  end

  -- Textkasten bleibt stehen: in der ROM steht ein Kasten, bis closetext ihn schließt oder der nächste Text ihn
  -- überschreibt – auch während special, turnobject usw. (Pokémon-Center: „O.K. Wir benötigen deine POKéMON.“ steht
  -- während der Heilmaschine).  Der Port nimmt den stehenden Kasten vor jedem Befehl vom Stapel, der keinen Kasten
  -- darunter duldet (src/script/gen2/Vm.lua STAYS_UNDER/closeStayed), weil die Karte unter einem Kasten oben auf dem
  -- Stapel nicht weiterläuft; ihn dort zu lassen, hält das Skript an → den abgeräumten Kasten nur noch über der Karte
  -- zeichnen (World:draw), bis der nächste Text, closetext, ein neuer Zustand auf dem Stapel, ein Kartenwechsel oder
  -- das Skriptende ihn ablöst.  Die Karte läuft dabei weiter wie im Port.  Ein Skriptmenü löst ihn nicht ab: die Frage
  -- steht in der ROM unter dem Menü (Drachenschrein, Duellturm), der Port zeichnet die Karte unter Gen2ScriptMenu.
  local function kasten_bleibt_einhaengen()
    local okw, World = G.port_modul("src.world.gen2.World")
    local oks, StateStack = G.port_modul("src.core.StateStack")
    if not (okw and oks and type(World) == "table" and type(StateStack) == "table")
        or type(World.holdStayedText) ~= "function" or type(World.showText) ~= "function"
        or type(World.draw) == "nil" or type(World.stepBody) ~= "function" or type(StateStack.push) ~= "function"
        or not (mod and mod.hooks and type(mod.hooks.wrap) == "function") then
      return
    end
    local geist, schliessen, kasten_zu   -- geist = { welt, kasten }
    local alt_halten, alt_text, alt_draw, alt_schritt, alt_push =
      World.holdStayedText, World.showText, World.draw, World.stepBody, StateStack.push
    World.holdStayedText = function(self, kind, ...)
      local box = kind == "close" and not schliessen and self:stayedTextUp() and self.stayedTextBox
      local erg = { alt_halten(self, kind, ...) }
      if box then geist = { self, box } end
      return unpack(erg)
    end
    World.showText = function(self, ...)
      geist, kasten_zu = nil, nil
      return alt_text(self, ...)
    end
    -- Frage mit promptbutton vor dem Menü (Drachenschrein): der Port nimmt den Kasten schon mit dem Tastendruck vom
    -- Stapel, ohne stehenden Kasten → beim Öffnen des Menüs die letzte Seite fertig getippt wieder aufbauen
    -- (TextBox opts.instant, wie askYesNo lastText), solange kein closetext dazwischen war
    local TextBox = require("src.render.TextBox")
    local alt_menue = World.openScriptMenu
    if type(alt_menue) == "function" then
      World.openScriptMenu = function(self, ...)
        local stack = self.game and self.game.stack
        local unter = false
        for _, st in ipairs(stack and stack.states or {}) do
          if type(st) == "table" and st.isTextBox then unter = true end
        end
        if not geist and not unter and not kasten_zu and self.lastText and self:scriptRunning() then
          geist = { self, TextBox.new(self.game, self.lastText, nil, { instant = true, waitButton = false }) }
        end
        return alt_menue(self, ...)
      end
    end
    local welt
    kasten_sichtbar = function()
      return geist ~= nil or (welt ~= nil and welt:stayedTextUp())
    end
    kasten_steht = function() return welt ~= nil and welt:stayedTextUp() end
    World.stepBody = function(self, ...)
      welt = self
      if geist and (geist[1] ~= self or self.mapSetup or not self:scriptRunning()) then geist = nil end
      return alt_schritt(self, ...)
    end
    World.draw = function(self, ...)
      local erg = { alt_draw(self, ...) }
      if geist and geist[1] == self then geist[2]:draw() end
      return unpack(erg)
    end
    -- unter einem Skriptmenü zeichnet der Port die Karte nicht neu → den Kasten mit dem Menü zeichnen
    local okm, ScriptMenu = G.port_modul("src.ui.gen2.ScriptMenu")
    if okm and type(ScriptMenu) == "table" and type(ScriptMenu.drawPanel) == "function" then
      local alt_panel = ScriptMenu.drawPanel
      ScriptMenu.drawPanel = function(self, ...)
        if geist then geist[2]:draw() end
        return alt_panel(self, ...)
      end
    end
    StateStack.push = function(stack, state, ...)
      -- ein Skriptmenü (loadmenu/verticalmenu) liegt in der ROM über dem Kasten, der Port zeichnet die Karte darunter
      if not (type(state) == "table" and state.screenId == "Gen2ScriptMenu") then geist = nil end
      return alt_push(stack, state, ...)
    end
    -- Kasten, der mit A zugeht (Text mit Tastendruck am Ende, src/render/TextBox.lua step: stack:pop): in der ROM
    -- bleibt er mit seiner letzten Seite stehen, bis closetext oder der nächste Text kommt (Mr. Pokémon: „… unter-
    -- suchen.“ steht während waitsfx/giveitem bis „GERHARD erhält RÄTSEL-EI.“, Silber 152 ebenso) → letzte Seite
    -- fertig getippt weiter zeichnen, solange das Skript läuft und nicht closetext folgt (Kristall auch vor closetext:
    -- dort steht der Kasten noch kasten_halten Frames, s. Skripttakt)
    local alt_pop = StateStack.pop
    StateStack.pop = function(stack, ...)
      local top = type(stack.top) == "function" and stack:top()
      local erg = { alt_pop(stack, ...) }
      if type(top) == "table" and top.isTextBox and not top.stay and not top.choice and not schliessen
          and welt and welt.game and welt.game.stack == stack and stack:top() == nil and welt.lastText
          and welt:scriptRunning() and not (welt.vm and welt.vm.nextOp == "closetext" and kasten_halten == 0) then
        geist = { welt, TextBox.new(welt.game, welt.lastText, nil, { instant = true, waitButton = false }) }
        kasten_zu = nil
      end
      return unpack(erg)
    end
    mod.hooks:wrap("script.command", function(weiter, ctx, name, args, cmd, ...)
      if name ~= "closetext" then return weiter(ctx, name, args, cmd, ...) end
      geist, schliessen, kasten_zu = nil, true, true
      local erg = { pcall(weiter, ctx, name, args, cmd, ...) }
      schliessen = nil
      if not erg[1] then error(erg[2], 0) end
      return unpack(erg, 2)
    end)
  end

  -- Schritttempo in Skriptbewegungen: die ROM geht slow_step, slow_slide_step und turn_away mit STEP_SLOW (32 Frames je
  -- Feld), step, slide_step und turn_in mit STEP_WALK (16), big_step, fast_slide_step und turn_waterfall mit STEP_BIKE
  -- (8; engine/overworld/movement.asm).  Der Port geht jeden Schritt mit 16 Frames (src/script/gen2/Movement.lua
  -- decodeByte ohne Tempo, src/world/gen2/Npc.lua/Player.lua scriptStep) – Siegfried im Laden Mahagonia und der
  -- Gang zum Gerät in der Ruhmeshalle sind dadurch doppelt so schnell → das Tempo beim Lesen des Bytes merken und dem
  -- gleich folgenden Skriptschritt geben; Figuren gehen danach wieder mit ihrem eigenen Tempo.
  local schritt_tempo = {}
  local function schritttempo_einhaengen()
    local okm, Movement = G.port_modul("src.script.gen2.Movement")
    local okn, NPC = G.port_modul("src.world.gen2.Npc")
    local okp, Player = G.port_modul("src.world.gen2.Player")
    if not (okm and okn and okp) or type(Movement) ~= "table" or type(NPC) ~= "table" or type(Player) ~= "table"
        or type(Movement.decodeByte) ~= "function" or type(NPC.scriptStep) ~= "function"
        or type(NPC.update) ~= "function" or type(Player.scriptStep) ~= "function" then return end
    local TEMPO = { [0x08] = 32, [0x10] = 8, [0x14] = 32, [0x1c] = 8, [0x20] = 32, [0x28] = 8 }
    local alt_dec = Movement.decodeByte
    Movement.decodeByte = function(b, ...)
      local act = alt_dec(b, ...)
      schritt_tempo.n = nil
      if type(act) == "table" and act.kind == "step" and type(b) == "number" and b < 0x2c then
        schritt_tempo.n = TEMPO[b - b % 4] or 16
      end
      return act
    end
    local alt_npc = NPC.scriptStep
    NPC.scriptStep = function(self, ...)
      local n = schritt_tempo.n
      schritt_tempo.n = nil
      local ok = alt_npc(self, ...)
      if ok and n then
        if n ~= 16 then self.stepFrames, self.dgm_tempo = n, true
        elseif self.dgm_tempo then self.stepFrames, self.dgm_tempo = nil, nil end
      end
      return ok
    end
    local alt_update = NPC.update
    NPC.update = function(self, ...)
      local erg = { alt_update(self, ...) }
      if self.dgm_tempo and not self.moving then self.stepFrames, self.dgm_tempo = nil, nil end
      return unpack(erg)
    end
    local alt_spieler = Player.scriptStep
    Player.scriptStep = function(self, ...)
      local n = schritt_tempo.n
      schritt_tempo.n = nil
      local ok = alt_spieler(self, ...)
      if ok and n then self.stepFrames = n end
      return ok
    end
  end

  -- Folgen („follow Anführer, Folger“): in der ROM läuft der Folger die Schritte des Anführers aus einer Warteschlange
  -- nach (StartFollow → QueueFollowerFirstStep, ApplyMovementToFollower, GetFollowerNextMovementByte; map_objects.asm):
  -- zuerst ein Schritt auf den Anführer zu (waagerecht, wenn die Spalten verschieden sind, sonst senkrecht), danach je
  -- Schritt des Anführers dessen vorigen Schritt – der Folger bleibt einen Schritt zurück, der letzte Schritt des
  -- Anführers vor stopfollow wird nicht nachgelaufen.  Der Port lässt den Folger nur auf das eben verlassene Feld
  -- treten, wenn er direkt daneben steht (src/world/gen2/World.lua startFollow/followStep); steht er schräg, bleibt er
  -- stehen (Laden Mahagonia: Spieler bleibt am Eingang, Ruhmeshalle: Spieler bleibt allein zurück) → Warteschlange
  -- wie in der ROM; ein Schritt, den der Folger noch nicht gehen kann, wartet, bis sein Schritt zu Ende ist.
  local function folgen_einhaengen()
    local okw, World = G.port_modul("src.world.gen2.World")
    if not okw or type(World) ~= "table" or type(World.startFollow) ~= "function"
        or type(World.followStep) ~= "function" or type(World.updateMovement) ~= "function" then return end
    local function richtung(dx, dy)
      if dx > 0 then return "right" elseif dx < 0 then return "left" elseif dy > 0 then return "down"
      elseif dy < 0 then return "up" end
    end
    local function nachlaufen(st)
      local folger = st.follower
      if not (st.schlange and #st.schlange >= 2 and folger and not folger.moving) then return end
      local s = table.remove(st.schlange, 1)
      schritt_tempo.n = s.tempo
      if s.sprung and folger.scriptJump then folger:scriptJump(s.dir)
      elseif folger.scriptStep then folger:scriptStep(s.dir) end
    end
    local alt_start = World.startFollow
    World.startFollow = function(self, ...)
      local erg = { alt_start(self, ...) }
      local st = self.followState
      if st and st.leader and st.follower then
        local l, f = st.leader, st.follower
        local dir = (l.cellX ~= f.cellX) and richtung(l.cellX - f.cellX, 0) or richtung(0, l.cellY - f.cellY)
        st.schlange = dir and { { dir = dir } } or {}
      end
      return unpack(erg)
    end
    World.followStep = function(self, leader, fromX, fromY)
      local st = self.followState
      if not (st and st.leader == leader and st.schlange) then return end
      local dx, dy = (leader.targetX or leader.cellX) - fromX, (leader.targetY or leader.cellY) - fromY
      local dir = richtung(dx, dy)
      if not dir then return end
      st.schlange[#st.schlange + 1] = { dir = dir, sprung = math.abs(dx) + math.abs(dy) > 1,
        tempo = leader.stepFrames or 16 }
      nachlaufen(st)
    end
    local alt_bewegung = World.updateMovement
    World.updateMovement = function(self, ...)
      local erg = { alt_bewegung(self, ...) }
      schritt_tempo.n = nil
      if self.followState then nachlaufen(self.followState) end
      return unpack(erg)
    end
  end

  -- Wasser: Johto- und Kanto-Tileset laufen in der ROM zusätzlich AnimateWaterPalette (tileset_anims.asm): bei geradem
  -- wTileAnimationTimer wird Farbe 0 der Wasserpalette (PAL_BG_WATER) zu Farbe 0, 1, 2, 1 (Timer & %110 = 0, 2, 4,
  -- 6) – das Glitzern verschwindet zeitweise, die Fläche wird einfarbig.  Der Port kennt den Schritt, führt ihn aber
  -- nicht aus (src/world/gen2/World.lua animLayers; die Karte ist mit fester Palette gebacken, imageFor/bakeMapImage)
  -- → je Stufe eine eigene Backung: Stufe im Kartenschlüssel (mapCacheKey, BorderFill.cacheKey), Farbe 0 der
  -- Wasserpalette in Palettes.bgSet ersetzt, beim Wechsel der Stufe die Bilder neu holen wie beim Höhlenflackern
  -- (pollCaveFlicker)
  local function wasserpalette_einhaengen()
    local okw, World = G.port_modul("src.world.gen2.World")
    local okp, Pal = G.port_modul("src.world.gen2.Palettes")
    local okb, BorderFill = G.port_modul("src.world.gen2.BorderFill")
    if not (okw and okp and okb and type(World) == "table" and type(Pal) == "table" and type(BorderFill) == "table"
        and type(World.pollTileAnim) == "function" and type(World.mapCacheKey) == "function"
        and type(Pal.bgSet) == "function" and type(BorderFill.cacheKey) == "function") then
      return
    end
    local WASSER = 4   -- PAL_BG_WATER ($03), 1-basiert
    local stufe = 1    -- Farbe, die gerade als Farbe 0 der Wasserpalette steht
    local mit = setmetatable({}, { __mode = "k" })
    local function hat_schritt(ts)
      if type(ts) ~= "table" then return false end
      if mit[ts] == nil then
        local ja = false
        for _, f in ipairs(ts.anim and ts.anim.frames or {}) do
          if f.func == "AnimateWaterPalette" then ja = true end
        end
        mit[ts] = ja
      end
      return mit[ts]
    end
    local alt_poll = World.pollTileAnim
    World.pollTileAnim = function(self, ...)
      local r = alt_poll(self, ...)
      local def = self.map and self.map.def
      local neu = 1
      if def and self.tilesets and hat_schritt(self.tilesets[def.tileset]) then
        local t = (self.animTimer or 0) % 8
        local e = t - t % 2
        neu = (e == 0 and 1) or (e == 4 and 3) or 2
      end
      if neu ~= stufe then
        stufe = neu
        self._mapKeyMemo = nil   -- die Randschlüssel (BorderFill) liegen dort fertig zusammengesetzt
        if self.mapImage and self.map then
          self.mapImage = self:imageFor(self.map.id) or self.mapImage
          for _, nb in ipairs(self.neighbors or {}) do nb.image = self:imageFor(nb.id) or nb.image end
        end
      end
      return r
    end
    local schluessel = {}
    local function mit_stufe(k)
      if stufe == 1 or type(k) ~= "string" then return k end
      local t = schluessel[stufe]
      if not t then t = {}; schluessel[stufe] = t end
      local v = t[k]
      if not v then v = k .. "|wasser" .. stufe; t[k] = v end
      return v
    end
    local alt_key, alt_rand = World.mapCacheKey, BorderFill.cacheKey
    World.mapCacheKey = function(self, ...) return mit_stufe(alt_key(self, ...)) end
    BorderFill.cacheKey = function(...) return mit_stufe(alt_rand(...)) end
    local kopien = setmetatable({}, { __mode = "k" })
    local alt_set = Pal.bgSet
    Pal.bgSet = function(...)
      local set = alt_set(...)
      if stufe == 1 or type(set) ~= "table" or type(set[WASSER]) ~= "table" or not set[WASSER][stufe] then return set end
      local k = kopien[set] or {}
      kopien[set] = k
      if not k[stufe] then
        local out, w = {}, set[WASSER]
        for i, v in pairs(set) do out[i] = v end
        out[WASSER] = { w[stufe], w[2], w[3], w[4] }
        k[stufe] = out
      end
      return k[stufe]
    end
  end

  -- Säulen im Zinnturm (TilesetTowerAnim): _AnimateTileset führt je Frame EINE Zeile des Programms aus, jede Säulen-
  -- kachel hat ihre eigene Zeile (AnimateTowerPillarTile) – in der ROM wechseln die Kacheln nacheinander, eine je
  -- Frame.  Der Port wählt das Bild aller Kacheln aus dem einen Timer, der am Ende des Durchgangs weiterzählt
  -- (src/world/gen2/World.lua pollTileAnim/animRow) → alle wechseln im selben Frame.  Hier zeigt die Kachel der Zeile i
  -- den neuen Timer erst, wenn der Durchgang Zeile i erreicht hat (animClock >= i - 1), davor noch den alten.
  local function turmsaeulen_einhaengen()
    local okw, World = G.port_modul("src.world.gen2.World")
    if not (okw and type(World) == "table" and type(World.animLayers) == "function"
        and type(World.animRow) == "function") then
      return
    end
    local zeile = setmetatable({}, { __mode = "k" })
    local alt_layers, alt_row = World.animLayers, World.animRow
    World.animLayers = function(self, tileset, ...)
      local wanted = alt_layers(self, tileset, ...)
      local frames = type(wanted) == "table" and tileset and tileset.anim and tileset.anim.frames
      for i, f in ipairs(frames or {}) do
        local layer = f.tile and wanted[f.tile]
        if f.func == "AnimateTowerPillarTile" and type(layer) == "table" then zeile[layer] = i end
      end
      return wanted
    end
    World.animRow = function(self, layer, ...)
      local i = zeile[layer]
      if i and (self.animClock or 0) < i - 1 then
        local t = self.animTimer
        self.animTimer = ((t or 0) - 1) % 8
        local r = alt_row(self, layer, ...)
        self.animTimer = t
        return r
      end
      return alt_row(self, layer, ...)
    end
  end

  -- Surfen in Gold/Silber: die DE-ROM zeigt die Surf-Figur in der Farbe des Spielers (Rot), der Port in der Palette
  -- des Sprite-Kopfs von SPRITE_SURF (PAL_OW_BLUE, blau-lila); in Kristall setzt der Port für die Spielerfigur selbst
  -- PAL_NPC_RED/BLUE (src/world/gen2/World.lua playerObjectDef, nur Kristall) → in Gold/Silber dieselbe Vorgabe mit Rot
  local function surffarbe_einhaengen(edition)
    if edition == "crystal" then return end
    local okw, World = G.port_modul("src.world.gen2.World")
    if not okw or type(World) ~= "table" or type(World.playerObjectDef) ~= "function" then return end
    local ROT = { palette = 8 }   -- PAL_NPC_RED: Objektpalette 0 (PAL_OW_RED)
    local alt = World.playerObjectDef
    World.playerObjectDef = function(self, ...)
      local def = alt(self, ...)
      if def == nil then return ROT end
      return def
    end
  end

  -- Namenseingabe, Figur-Symbol oben links (Spieler, Rivale): die ROM färbt es mit den Objektpaletten des
  -- Team-Bildschirms (Rot 31,7,4, Blau 10,14,20 – dieselben wie beim Pokémon-Symbol), der Port mit der Palette der
  -- Figur auf der Karte (src/world/gen2/World.lua nameRival, src/ui/gen2/NamePick.lua: Palettes.spritePalette, Rot
  -- 31,7,1) → gleichen Platz in data.gen2Palettes.partyMenu nehmen
  local function namensymbol_einhaengen()
    local okn, NS = G.port_modul("src.ui.gen2.NamingScreen")
    if not okn or type(NS) ~= "table" or type(NS.new) ~= "function" then return end
    local function gleich(a, b)
      if type(a) ~= "table" or type(b) ~= "table" then return false end
      for i = 2, 3 do   -- die beiden Farben der Figur (0 ist durchsichtig, 3 schwarz)
        local x, y = a[i], b[i]
        if type(x) ~= "table" or type(y) ~= "table" or x[1] ~= y[1] or x[2] ~= y[2] or x[3] ~= y[3] then return false end
      end
      return true
    end
    local alt = NS.new
    NS.new = function(game, opts, ...)
      local pals = game and game.data and game.data.gen2Palettes
      if type(opts) == "table" and opts.iconColors and not opts.mon and type(pals) == "table"
          and type(pals.objects) == "table" and type(pals.partyMenu) == "table" then
        for _, satz in pairs(pals.objects) do
          for i, pal in ipairs(type(satz) == "table" and satz or {}) do
            if pals.partyMenu[i] and gleich(pal, opts.iconColors) then
              opts.iconColors = pals.partyMenu[i]
              return alt(game, opts, ...)
            end
          end
        end
      end
      return alt(game, opts, ...)
    end
  end

  -- Namensvorschläge (NamePick): der Port führt die englischen Listen (NamePick.PRESETS/PRESETS_FEMALE) und
  -- „NEW NAME“; die DE-ROM hat eigene Namen und als ersten Punkt „NAME“.  Listen an Ort und Stelle ersetzen
  -- (presetsFor liest dieselben Tabellen); die Startvorgabe field.boot.namePresets.player setzt tabellen().
  local function namen_einhaengen(n2, edition)
    if type(n2) ~= "table" or type(n2.m) ~= "table" then return end
    local ok, NP = G.port_modul("src.ui.gen2.NamePick")
    if not ok or type(NP) ~= "table" or type(NP.new) ~= "function" then return end
    local function setze(tab, l)
      if type(tab) ~= "table" or type(l) ~= "table" then return end
      for i = #tab, 1, -1 do tab[i] = nil end
      for i = 2, #l do tab[#tab + 1] = l[i] end
    end
    if type(NP.PRESETS) == "table" then setze(NP.PRESETS[edition], n2.m) end
    if type(NP.PRESETS_FEMALE) == "table" and n2.w then setze(NP.PRESETS_FEMALE[edition], n2.w) end
    local alt = NP.new
    NP.new = function(game, opts, ...)
      local self = alt(game, opts, ...)
      if type(self) == "table" and type(self.items) == "table" then
        local l = (self.gender == "female" and n2.w) or n2.m
        self.items[1] = l[1]
      end
      return self
    end
    -- Titel im oberen Rahmen: der Port setzt „NAME“ fest auf Spalte 2 (NamePick TITLE_X) und räumt nur darunter den
    -- Rahmen weg; die ROM setzt ihren Titel samt Leerzeichen ab der Einrückung (DE-Gold „ NAME “ ab Spalte 1)
    local ti = n2.titel
    if type(ti) == "table" and type(ti.text) == "string" and type(NP.drawPanel) == "function" then
      local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
      local Font = require("src.render.Font")
      local alt_draw = NP.drawPanel
      NP.drawPanel = function(self, ...)
        local Gr = love.graphics
        local pr, re = Chrome.print, Gr.rectangle
        local gesehen = false
        Chrome.print = function(text, x, y, ...)
          if y == 0 and x == 2 and not gesehen then
            gesehen = true
            local breite = #Font.split(ti.text)
            Gr.setColor(1, 1, 1, 1)
            re("fill", ti.x * 8, 0, breite * 8, 8)
            return pr(ti.text, ti.x, 0, ...)
          end
          return pr(text, x, y, ...)
        end
        Gr.rectangle = function(mode, x, y, w, h, ...)
          if mode == "fill" and x == 16 and y == 0 and h == 8 and not gesehen then return end
          return re(mode, x, y, w, h, ...)
        end
        local erg = { pcall(alt_draw, self, ...) }
        Chrome.print, Gr.rectangle = pr, re
        if not erg[1] then error(erg[2], 0) end
        -- Unter dem Menü bleibt in der ROM das Textfenster mit Eichs Frage stehen (NamePlayer ruft das Menü über
        -- _OakText6 auf, ohne das Fenster zu löschen); der Port-Bildschirm ist deckend und zeigt es nicht
        local dt = self.game and self.game.data and self.game.data.text
        local frage = type(dt) == "table" and dt._OakText6
        if type(frage) == "string" then
          local CommonText = require("src.core.gen2.CommonText")
          local seiten = CommonText.pages(frage)
          local zeilen = seiten and seiten[#seiten]
          if type(zeilen) == "table" then
            Chrome.box(0, 12, 20, 6)
            for i = 1, math.min(#zeilen, 2) do Chrome.print(zeilen[i], 1, 12 + i * 2) end
          end
        end
        return unpack(erg, 2)
      end
    end
  end

  -- Pfeile der Uhr- und Wochentagswahl: der Port zeichnet sie als Näherung (src/ui/gen2/InitClock.lua arrow, vier
  -- Zeilen 1/3/5/7); die ROM lädt eigene Kacheln über ♂/♀ (TimeSetUpArrowGFX/TimeSetDownArrowGFX, sechs Zeilen 2/4/6)
  -- → nach den Pfeilen des Ports, unmittelbar vor dem Wert (Chrome.printThrough in drawPanel), die Zellen mit den
  -- Kacheln der DE-ROM neu zeichnen (Papier, dann Tinte der Palette des Kastens)
  local function uhrpfeile_einhaengen(pf)
    if type(pf) ~= "table" or type(pf.oben) ~= "table" or type(pf.unten) ~= "table" then return end
    local oki, IC = G.port_modul("src.ui.gen2.InitClock")
    if not oki or type(IC) ~= "table" or type(IC.drawPanel) ~= "function" or type(IC.pickerBox) ~= "function" then
      return
    end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local GbcPalette = require("src.render.GbcPalette")
    local function zelle(tx, ty, zeilen, pal)
      local Gr = love.graphics
      local papier = GbcPalette.color(pal, 1) or pal[1]
      local tinte = GbcPalette.color(pal, 4) or pal[4]
      Gr.setColor(papier[1] / 255, papier[2] / 255, papier[3] / 255, 1)
      Gr.rectangle("fill", tx * 8, ty * 8, 8, 8)
      Gr.setColor(tinte[1] / 255, tinte[2] / 255, tinte[3] / 255, 1)
      for y, bits in ipairs(zeilen) do
        for x = 0, 7 do
          if math.floor(bits / 2 ^ (7 - x)) % 2 == 1 then Gr.rectangle("fill", tx * 8 + x, ty * 8 + y - 1, 1, 1) end
        end
      end
      Gr.setColor(1, 1, 1, 1)
    end
    local alt = IC.drawPanel
    IC.drawPanel = function(self, ...)
      local pt = Chrome.printThrough
      Chrome.printThrough = function(text, tx, ty, pal, ...)
        local _, by, _, bh, px, wx, wy = self:pickerBox()
        if px and tx == wx and ty == wy and type(pal) == "table" then
          Chrome.printThrough = pt
          zelle(px, by, pf.oben, pal)
          zelle(px, by + bh + 1, pf.unten, pal)
        end
        return pt(text, tx, ty, pal, ...)
      end
      return danach(function() Chrome.printThrough = pt end, alt, self, ...)
    end
  end

  -- Uhr stellen (InitClock): die DE-Texte sind länger und rollen (<CONT>, im Port „\v“); InitClock:pages kennt nur
  -- „\n“ und „\f“ (ab der dritten Zeile eine Seite je Zeile mit der vorigen darüber, wie home/text.asm) → „\v“ als
  -- weitere Zeile, damit jede Rollzeile stehen bleibt.  Gezeichnet wird über Chrome.printWrapped, dessen Umbruch
  -- (Chrome.wrap) Leerzeichen zusammenzieht („Wow!  0 min.?“: die ROM druckt die Minuten zweistellig) → Zeilen, die
  -- passen, bleiben dort wörtlich.
  local function uhrtext_einhaengen()
    local oki, IC = G.port_modul("src.ui.gen2.InitClock")
    if not oki or type(IC) ~= "table" or type(IC.question) ~= "function" or type(IC.drawPanel) ~= "function" then
      return
    end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local Font = require("src.render.Font")
    local alt_frage, alt_zeichnen = IC.question, IC.drawPanel
    IC.question = function(self, ...)
      local t = alt_frage(self, ...)
      return type(t) == "string" and (t:gsub("\v", "\n")) or t
    end
    IC.drawPanel = function(self, ...)
      local wrap = Chrome.wrap
      Chrome.wrap = function(text, width, ...)
        local budget = (width or Chrome.SCREEN_W) * 8
        local zeilen = {}
        for z in (tostring(text or "") .. "\n"):gmatch("(.-)\n") do
          if Font.width(z) <= budget then
            zeilen[#zeilen + 1] = z
          else
            for _, w in ipairs(wrap(z, width, ...)) do zeilen[#zeilen + 1] = w end
          end
        end
        return zeilen
      end
      return danach(function() Chrome.wrap = wrap end, alt_zeichnen, self, ...)
    end
  end

  -- Sommerzeit-Frage der Mutter (InitialSetDSTFlag/InitialClearDSTFlag): die ROM druckt die Uhrzeit mit
  -- PrintHoursMins im 12-Stunden-Format, Stunde zweistellig mit Leerzeichen, dann AM/PM („10:00 AM SZ,“); der Port
  -- schreibt „%d:%02d“ (src/script/gen2/Specials.lua dstConfirmTime) → die Zeit am Anfang des Textes umsetzen
  local function sommerzeit_einhaengen(ap)
    if type(ap) ~= "table" or type(ap.am) ~= "string" or type(ap.pm) ~= "string" then return end
    local oks, Specials = G.port_modul("src.script.gen2.Specials")
    if not oks or type(Specials) ~= "table" or type(Specials.HANDLERS) ~= "table" then return end
    local function zeit(h, m)
      h = tonumber(h)
      local h12 = h % 12 == 0 and 12 or h % 12
      return ("%2d:%s %s"):format(h12, m, h < 12 and ap.am or ap.pm)
    end
    for _, name in ipairs({ "InitialSetDSTFlag", "InitialClearDSTFlag" }) do
      local alt = Specials.HANDLERS[name]
      if type(alt) == "function" then
        local neu = function(vm, ...)
          if type(vm) ~= "table" or type(vm.showRaw) ~= "function" then return alt(vm, ...) end
          local eigen, sr = rawget(vm, "showRaw"), vm.showRaw
          vm.showRaw = function(v, text, ...)
            if type(text) == "string" then text = text:gsub("^(%d+):(%d%d)", zeit, 1) end
            return sr(v, text, ...)
          end
          return danach(function() rawset(vm, "showRaw", eigen) end, alt, vm, ...)
        end
        Specials.HANDLERS[name] = neu
        if type(Specials.ALL) == "table" and Specials.ALL[name] == alt then Specials.ALL[name] = neu end
      end
    end
  end

  -- Sichern abgelehnt (NEIN/B bei „Möchtest du das Spiel SICHERN?“ oder beim Überschreiben): die ROM kehrt ins
  -- Startmenü zurück (StartMenu_Save: SaveMenu mit Carry → a = 0, Menü bleibt), der Port schließt Speicher- und
  -- Startmenü (src/core/Game2.lua pushStartMenuItem „save“ onDone) → ohne Sichern nur den Speicherbildschirm schließen
  local function sichern_einhaengen()
    local oks, SaveMenu = G.port_modul("src.ui.gen2.SaveMenu")
    if not oks or type(SaveMenu) ~= "table" or type(SaveMenu.finish) ~= "function" then return end
    local alt = SaveMenu.finish
    SaveMenu.finish = function(self, saved, ...)
      local stack = type(self) == "table" and self.game and self.game.stack
      if saved ~= true and type(stack) == "table" and type(stack.top) == "function" and stack:top() == self then
        stack:pop()
        return
      end
      return alt(self, saved, ...)
    end
  end

  -- Wochentagswahl (daten.wochentag): Kasten, Pfeile und Wochentag an die Stellen der DE-ROM (der Port setzt sie nach
  -- der EN-ROM: src/ui/gen2/InitClock.lua pickerBox, Phase „day“)
  local function wochentag_einhaengen(wt)
    if type(wt) ~= "table" then return end
    local oki, IC = G.port_modul("src.ui.gen2.InitClock")
    if not oki or type(IC) ~= "table" or type(IC.pickerBox) ~= "function" then return end
    local alt = IC.pickerBox
    IC.pickerBox = function(self, ...)
      if self.phase == "day" then return wt.x, wt.y, wt.w, wt.h, wt.px, wt.tx, wt.ty end
        return alt(self, ...)
    end
  end

  -- Startmenü, Käferwettbewerb-Fenster: die DE-ROM setzt die Werte auf die festen Spalten des Originals
  -- (StartMenu_DrawBugContestStatusBox: 8, LEVEL 7, BÄLLE 8 – „BESITZ:KEINE“ ohne Lücke), der Port rückt sie hinter
  -- längere Beschriftungen (StartMenu valueColumn) → feste Spalten wie im Original
  local WETTBEWERB_SPALTE = { [1] = 8, [3] = 7, [5] = 8 }
  local function wettbewerb_einhaengen()
    local oks, StartMenu = G.port_modul("src.ui.gen2.StartMenu")
    if not oks or type(StartMenu) ~= "table" or type(StartMenu.drawContestStatus) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local alt = StartMenu.drawContestStatus
    StartMenu.drawContestStatus = function(...)
      local pr = Chrome.print
      Chrome.print = function(text, x, y, ...)
        if x ~= 1 and WETTBEWERB_SPALTE[y] then x = WETTBEWERB_SPALTE[y] end
        return pr(text, x, y, ...)
      end
      return danach(function() Chrome.print = pr end, alt, ...)
    end
  end

  -- Beutel-Untermenü: DE-Gold/-Silber setzen es rechts (x 13) wie Kristall, EN-Gold/-Silber links; der Port wählt
  -- die Spalte nach Edition (PackMenu:submenuColumn) → Spalte der DE-ROM (Rezept beutel_spalte)
  local function beutel_einhaengen(spalte)
    if type(spalte) ~= "number" then return end
    local _, PackMenu = G.port_modul("src.ui.gen2.PackMenu")
    PackMenu.submenuColumn = function() return spalte end
  end

  -- TM-Tasche: VM-Zeilen tragen in der DE-ROM den Buchstaben „V“ vor der Nummer (daten.vm.tasche), der Port setzt
  -- „H“ (PackMenu tmhmLabelFor) → nach jedem Aufbau der Zeilen den ersten Buchstaben tauschen
  local function tasche_einhaengen(vm)
    if type(vm) ~= "table" or type(vm.tasche) ~= "string" or vm.tasche == "" then return end
    local okp, PackMenu = G.port_modul("src.ui.gen2.PackMenu")
    if not okp or type(PackMenu) ~= "table" or type(PackMenu.rebuild) ~= "function" then return end
    local alt = PackMenu.rebuild
    PackMenu.rebuild = function(self, ...)
      local erg = { alt(self, ...) }
      for _, row in ipairs(type(self.rows) == "table" and self.rows or {}) do
        if type(row) == "table" and type(row.tmhmLabel) == "string" and tostring(row.id):match("^HM_")
            and row.tmhmLabel:match("^%a%d") then
          row.tmhmLabel = vm.tasche .. row.tmhmLabel:sub(2)
        end
      end
      return unpack(erg)
    end
  end

  -- Team-Bildschirm mit Item-Meldung („TAUBSI erreicht Level 15!“, PartyMenu itemResult): die DE-ROM zeichnet das Team
  -- danach ohne Menü-Cursor neu, der Port lässt ▶ auf dem gewählten POKéMON stehen; mit offenem Untermenü s. u.
  local function team_cursor_einhaengen()
    local okp, PartyMenu = G.port_modul("src.ui.gen2.PartyMenu")
    if not okp or type(PartyMenu) ~= "table" or type(PartyMenu.drawPanel) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local alt = PartyMenu.drawPanel
    PartyMenu.drawPanel = function(self, ...)
      local r = self.itemResult
      local meldung = type(r) == "table" and r.text and not self.submenu
      -- liegt ein anderer Bildschirm darüber (Geben/Nehmen, HeldItemMenu), steht der Team-Cursor in der ROM hohl da
      local stack = type(self.game) == "table" and self.game.stack
      local verdeckt = not meldung and type(stack) == "table" and type(stack.top) == "function" and stack:top() ~= self
      if not meldung and not self.submenu and not verdeckt then return alt(self, ...) end
      local cu, pr = Chrome.cursor, Chrome.print
      if meldung then
        Chrome.cursor = function(tx, ...) if tx == 0 then return end return cu(tx, ...) end
      else
        -- Untermenü (STATUS/TAUSCH/…): PokemonActionSubmenu löscht die Zeile der Aufforderung, und der Cursor des
        -- gewählten POKéMON wird zum hohlen ▷
        Chrome.cursor = function(tx, ty, hollow, ...)
          if tx == 0 then return cu(tx, ty, true, ...) end
          return cu(tx, ty, hollow, ...)
        end
        if self.submenu then
          Chrome.print = function(text, tx, ty, ...)
            if tx == 1 and ty == 16 then return end
            return pr(text, tx, ty, ...)
          end
        end
      end
      return danach(function() Chrome.cursor, Chrome.print = cu, pr end, alt, self, ...)
    end
  end

  -- Team-Untermenü (PartyMenu:drawSubmenu): der Port hat den EN-Kasten ab Spalte 6 (MonSubmenu menu_coords 6, 0, 19,
  -- 17); die DE-ROM beginnt eine Spalte weiter links (daten.teammenue) → Kasten, Cursor und Beschriftungen umsetzen
  local function teammenue_einhaengen(links)
    if type(links) ~= "number" or links == 6 then return end
    local okp, PartyMenu = G.port_modul("src.ui.gen2.PartyMenu")
    if not okp or type(PartyMenu) ~= "table" or type(PartyMenu.drawSubmenu) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local dx = links - 6
    local alt = PartyMenu.drawSubmenu
    PartyMenu.drawSubmenu = function(self, ...)
      if type(self.submenu) ~= "table" or self.submenu.battle then return alt(self, ...) end
      local bx, pr, cu = Chrome.box, Chrome.print, Chrome.cursor
      Chrome.box = function(x, y, w, h, ...)
        if x == 6 and w == 14 then return bx(links, y, w - dx, h, ...) end
        return bx(x, y, w, h, ...)
      end
      Chrome.print = function(text, x, y, ...)
        if x == 8 then x = 8 + dx end
        return pr(text, x, y, ...)
      end
      Chrome.cursor = function(x, y, ...)
        if x == 7 then x = 7 + dx end
        return cu(x, y, ...)
      end
      return danach(function() Chrome.box, Chrome.print, Chrome.cursor = bx, pr, cu end, alt, self, ...)
    end
  end

  -- Box-Untermenüs (Ablegen/Mitnehmen/Bewegen): der DE-Menükopf beginnt weiter links (MITNEHMEN, FREILASSEN),
  -- rechter Rand bleibt.  Während BoxMenu:drawPanel nach dem Untermenü-Rahmen: Rahmen, Cursor und Zeilen umsetzen.
  local function boxmenue_einhaengen(bm)
    if type(bm) ~= "table" or not bm.de_x or bm.de_x == bm.en_x then return end
    local okB, BoxMenu = G.port_modul("src.ui.gen2.BoxMenu")
    if not okB or type(BoxMenu.drawPanel) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local links = bm.en_x - bm.de_x
    local alt = BoxMenu.drawPanel
    BoxMenu.drawPanel = function(...)
      local box, cur, pr = Chrome.box, Chrome.cursor, Chrome.print
      local im_menue = false
      Chrome.box = function(x, y, w, h, ...)
        if x == bm.en_x and y == 4 and h == 10 then
          im_menue = true
          return box(x - links, y, w + links, h, ...)
        end
        return box(x, y, w, h, ...)
      end
      Chrome.cursor = function(x, y, ...)
        if im_menue and x == bm.en_x + 1 then x = x - links end
        return cur(x, y, ...)
      end
      Chrome.print = function(t, x, y, ...)
        if im_menue and x == bm.en_x + 2 then x = x - links end
        return pr(t, x, y, ...)
      end
      return danach(function() Chrome.box, Chrome.cursor, Chrome.print = box, cur, pr end, alt, ...)
    end
  end

  -- PC-Menüs (CenterPcMenu „Zugriff auf wessen PC?“, ItemPcMenu „PC von …“): der Port zeichnet den Kasten 16 breit und
  -- mindestens 12 hoch (menu_coords 0, 0, 15, 12); die DE-ROM ist eine Spalte breiter (x2 = 16) und der Kasten so hoch,
  -- wie die Einträge brauchen (Einträge × 2 + 2, wie im Original zu sehen)
  local function pcmenue_einhaengen(pm)
    if type(pm) ~= "table" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local MODULE = { ["src.ui.gen2.CenterPcMenu"] = pm.zentrum, ["src.ui.gen2.ItemPcMenu"] = pm.spieler }
    for modul, breite in pairs(MODULE) do
      local okm, M = G.port_modul(modul)
      if okm and type(M) == "table" and type(M.drawPanel) == "function" and type(breite) == "number" then
        local alt = M.drawPanel
        M.drawPanel = function(self, ...)
          local bx = Chrome.box
          local n = type(self.entries) == "table" and #self.entries or 0
          Chrome.box = function(x, y, w, h, ...)
            if x == 0 and y == 0 and w == 16 and n > 0 and h == math.max(12, n * 2 + 2) then
              return bx(0, 0, breite, n * 2 + 2, ...)
            end
            return bx(x, y, w, h, ...)
          end
          return danach(function() Chrome.box = bx end, alt, self, ...)
        end
      end
    end
  end

  -- Laden, Kaufen: solange eine Ware gewählt ist (Menge, Preisfrage, Meldungen), zeigt die DE-ROM in der Liste den
  -- hohlen Cursor ▷ (ScrollingMenu: PlaceHollowCursor), der Port den vollen ▶ (MartMenu:drawBuyList)
  local function laden_cursor_einhaengen()
    local okm, MartMenu = G.port_modul("src.ui.gen2.MartMenu")
    if not okm or type(MartMenu) ~= "table" or type(MartMenu.drawBuyList) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local alt = MartMenu.drawBuyList
    MartMenu.drawBuyList = function(self, ...)
      if not (self.phase == "buyQuantity" or self.message or self.confirm) then return alt(self, ...) end
      local cu = Chrome.cursor
      Chrome.cursor = function(tx, ty) return cu(tx, ty, true) end
      return danach(function() Chrome.cursor = cu end, alt, self, ...)
    end
  end

  -- Karten-Flip (CardFlip:drawPanel): Münzfenster in der EN-Lage (Kasten 9,15 9×1, „COIN“ 10,16, Zahl 15,16);
  -- die DE-ROM setzt es breiter und weiter links (daten.muenzen) → Kasten und Beschriftung umsetzen
  local function muenzen_einhaengen(mz)
    if type(mz) ~= "table" or not mz.w then return end
    local okc, CardFlip = G.port_modul("src.ui.gen2.CardFlip")
    if not okc or type(CardFlip) ~= "table" or type(CardFlip.drawPanel) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local alt = CardFlip.drawPanel
    CardFlip.drawPanel = function(...)
      local tb, pr = Chrome.textbox, Chrome.print
      Chrome.textbox = function(x, y, w, h, ...)
        if x == 9 and y == 15 and w == 9 and h == 1 then return tb(mz.x, mz.y, mz.w, mz.h, ...) end
        return tb(x, y, w, h, ...)
      end
      Chrome.print = function(text, x, y, ...)
        if y == 16 and x == 10 then x, y = mz.lx, mz.ly
        elseif y == 16 and x == 15 then x, y = mz.zx, mz.zy end
        return pr(text, x, y, ...)
      end
      return danach(function() Chrome.textbox, Chrome.print = tb, pr end, alt, ...)
    end
  end

  -- Käferwettbewerb, Tausch-Bildschirm (ContestMenu:drawMonBox): der Port setzt Beschriftung und KP-Zahl in die
  -- EN-Spalten 5 und 11 (Zeile Kasten + 4); die DE-ROM eine Spalte weiter links (daten.kaefertausch)
  local function kaefertausch_einhaengen(kt)
    if type(kt) ~= "table" or not kt.gesu or not kt.kp then return end
    local okc, CM = G.port_modul("src.ui.gen2.ContestMenu")
    if not okc or type(CM) ~= "table" or type(CM.drawMonBox) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local alt = CM.drawMonBox
    CM.drawMonBox = function(self, boxY, ...)
      local pr = Chrome.print
      Chrome.print = function(text, x, y, ...)
        if y == (boxY or 0) + 4 then
          if x == 5 then x = kt.gesu elseif x == 11 then x = kt.kp end
        end
        return pr(text, x, y, ...)
      end
      return danach(function() Chrome.print = pr end, alt, self, boxY, ...)
    end
  end

  -- Diplom (Diploma:drawPanel): der Port setzt den Namen fest auf 9,5 (EN „PLAYER“ endet in Spalte 7) und die
  -- Bestätigung zeilenweise ab 2,8 (eine Zeile je <NEXT>); die DE-ROM schreibt den Namen eine Spalte hinter
  -- „TRAINER“ und die Zeilen im Abstand zwei (daten.diplom)
  local function diplom_einhaengen(dp)
    if type(dp) ~= "table" or type(dp.wort) ~= "table" or type(dp.text) ~= "table" then return end
    local okd, Diploma = G.port_modul("src.ui.gen2.Diploma")
    if not okd or type(Diploma) ~= "table" or type(Diploma.drawPanel) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local Font = require("src.render.Font")
    local alt = Diploma.drawPanel
    Diploma.drawPanel = function(...)
      local pt = Chrome.printThrough
      local ende
      Chrome.printThrough = function(text, x, y, ...)
        if x == 2 and y == 5 then
          x, y = dp.wort[1], dp.wort[2]
          local ok, codes = pcall(Font.encode, text)
          ende = x + (ok and type(codes) == "table" and #codes or #tostring(text))
        elseif x == 9 and y == 5 then
          if dp.name == "hinter_wort" then
            if ende then x, y = ende + 1, dp.wort[2] end
          elseif type(dp.name) == "table" then
            x, y = dp.name[1], dp.name[2]
          end
        elseif x == 2 and y >= 8 and y <= 12 then
          x, y = dp.text[1], dp.text[2] + (y - 8) * 2
        end
        return pt(text, x, y, ...)
      end
      return danach(function() Chrome.printThrough = pt end, alt, ...)
    end
  end

  -- Spielautomat, Einsatz (SlotMachine:drawPanel, phase "bet"): der Port setzt das Textfenster schmal (0,12 12×4) und
  -- das Einsatzmenü fest auf 14,10 – 19,17 mit „ 3“; die ROM zeigt das volle Textfenster und darüber das Menü mit den
  -- Koordinaten und Einträgen der DE-ROM (daten.einsatz)
  local function einsatz_einhaengen(e)
    if type(e) ~= "table" or not e.x1 or type(e.labels) ~= "table" then return end
    local oks, SM = G.port_modul("src.ui.gen2.SlotMachine")
    if not oks or type(SM) ~= "table" or type(SM.drawPanel) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local dy = e.y1 - 10
    local alt = SM.drawPanel
    SM.drawPanel = function(self, ...)
      if self.phase ~= "bet" then return alt(self, ...) end
      local tb, cu, pr = Chrome.textbox, Chrome.cursor, Chrome.print
      Chrome.textbox = function(x, y, w, h, ...)
        if x == 0 and y == 12 and w == 12 and h == 4 then return tb(0, 12, 18, 4, ...) end
        if x == 14 and y == 10 and w == 4 and h == 6 then
          return tb(e.x1, e.y1, e.x2 - e.x1 - 1, e.y2 - e.y1 - 1, ...)
        end
        return tb(x, y, w, h, ...)
      end
      Chrome.cursor = function(x, y, ...)
        if x == 15 and (y == 12 or y == 14 or y == 16) then return cu(e.x1 + 1, y + dy, ...) end
        return cu(x, y, ...)
      end
      Chrome.print = function(text, x, y, ...)
        if x == 16 and (y == 12 or y == 14 or y == 16) and type(text) == "string" and text:match("^%s*%d$") then
          return pr(e.labels[(y - 10) / 2] or text, e.x1 + 2, y + dy, ...)
        end
        return pr(text, x, y, ...)
      end
      return danach(function() Chrome.textbox, Chrome.cursor, Chrome.print = tb, cu, pr end, alt, self, ...)
    end
  end

  -- Trainerpass: die DE-ROM setzt den Spielernamen auf Spalte 2 (ihr „NAME/“ ist leer), der Port fest auf
  -- Spalte 7 (src/ui/gen2/TrainerCard.lua drawTopHalf) → in der Zeile 2 die Spalte umsetzen (Rezept trainerpass)
  local function trainerpass_einhaengen(tp)
    if type(tp) ~= "table" then return end
    local okt, TC = G.port_modul("src.ui.gen2.TrainerCard")
    if not okt or type(TC) ~= "table" or type(TC.print) ~= "function" then return end
    local alt, en_x, de_x = TC.print, tp.en_x, tp.de_x
    TC.print = function(self, text, tx, ty, ...)
      if ty == 2 and tx == en_x then tx = de_x end
      return alt(self, text, tx, ty, ...)
    end
  end

  -- ================================================================ 5. Haken: Kampf

  -- Attackenliste im Kampf: die ROM setzt auf leere Plätze ein „-“ (ListMoves .nonmove_loop), der Port zeichnet nur
  -- die vorhandenen Attacken (src/ui/gen2/BattleState.lua drawBottom, moveMenu) → in drawMoveInfoBox, das nur dort
  -- läuft, die leeren Zeilen 13 + i an Spalte 6 mit „-“ füllen
  local function attacken_striche_einhaengen()
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    if not okb or type(BS) ~= "table" or type(BS.drawMoveInfoBox) ~= "function" or type(BS.playerMoves) ~= "function" then
      return
    end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local alt = BS.drawMoveInfoBox
    BS.drawMoveInfoBox = function(self, ...)
      local ok, moves = pcall(self.playerMoves, self)
      if ok and type(moves) == "table" then
        for i = #moves + 1, 4 do Chrome.printThrough("-", 6, 13 + i - 1, Chrome.DEFAULT_BOX_PALETTE) end
      end
      return alt(self, ...)
    end
  end

  -- Pokémon herausgeschickt („Los! …!“, „… in den Kampf!“): in der ROM steht die Zeile nach der Animation noch eine
  -- Weile, erst dann kommen die Statusleiste der Seite und das Nächste (Kampfmenü bzw. „Los! …!“); der Port zeigt beides
  -- sofort nach der Animation (src/ui/gen2/BattleState.lua finishSendOut) → Statusleiste zurückhalten und die
  -- Warteschlange aufhalten (messageDelay, wie TEXT_PAUSE).  Gemessen an den DE-Läufen (Textspur, Frames bis zur
  -- nächsten Zeile, je Art und Lage):
  --   Gold/Silber: die Ruhe ist um NACHLAUF Frames länger als der Ruf im Port – beim Kampfbeginn (Gegner 68, Spieler
  --     37) wie beim Nachschicken des Gegners nach einem K.O. (41);
  --   Kristall, Gegner: das Frontbild bewegt sich (AnimateFrontpic, der Ruf läuft dabei mit, ShowSetEnemyMonAndSend-
  --     OutAnimation wartet nicht auf ihn); die Ruhe hängt an der Animation, nicht am Ruf: NACH_ANIMATION Frames nach
  --     ihrem Ende (Kampfbeginn 99, Nachschicken 71; Spieler wie Gold/Silber);
  --   Spieler schickt nach (K.O., Wechsel): Ruhe 42 (DE TAUBSI 99 Frames bis zum leeren Kasten).  Die Zeile „Los! …!“
  --     (SendOutMonText → BattleTextbox, _BattleMonNicknameText endet mit „done“) wartet in der ROM nicht auf A; der Port hält sie wie eine normale
  --     Meldung (src/ui/gen2/BattleState.lua advanceQueue: messageTimer = MESSAGE_FRAMES, Ereignis „send“ aus
  --     src/battle/gen2/Battle.lua Battle:switch) und zeigt nach der Animation ▼ → messageTimer 0.
  --   Spieler, danach: SendOutPlayerMon endet mit UpdatePlayerHUD, gleich darauf leert EmptyBattleTextbox den Kasten
  --     (DoBattle, ForcePlayerMonChoice, BattleMonEntrance in engine/battle/core.asm); bis zum Kampfmenü bzw. der
  --     nächsten Zeile steht der leere Kasten LEER Frames (DE-Läufe 11–25, meist 13–18).  Der Port lässt „Los! …!“ bis
  --     zum Menü stehen → Statusleiste und leerer Kasten LEER Frames vor dem Ende der Wartezeit.
  local NACHLAUF = { player = 37, player_nach = 42, enemy = 68, enemy_nach = 41 }
  local NACH_ANIMATION = { enemy = 99, enemy_nach = 71 }
  local LEER = 15
  local function los_einhaengen()
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    if not okb or type(BS) ~= "table" or type(BS.finishSendOut) ~= "function" or type(BS.advanceQueue) ~= "function" then
      return
    end
    local Sound = require("src.core.Sound")
    local wartet = setmetatable({}, { __mode = "k" })
    local geschickt = setmetatable({}, { __mode = "k" })
    local alt_fertig, alt_queue = BS.finishSendOut, BS.advanceQueue
    local _, MonAnim = G.port_modul("src.render.MonAnim")
    BS.finishSendOut = function(self, after, ...)
      local erg = { alt_fertig(self, after, ...) }
      if type(after) ~= "table" then return unpack(erg) end
      local lage = after.side
      local g = geschickt[self] or {}
      geschickt[self] = g
      if g[lage] then lage = lage .. "_nach" end
      g[after.side] = true
      -- Kristall: der Trainer schickt mit ANIM_MON_SLOW (ShowSetEnemyMonAndSendOutAnimation, PokeAnim_Setup2: jede
      -- Dauer × 1,25), der Port nimmt die normale Animation des Kampfbeginns (BattleState:startFrontAnim „battle“)
      local fa = after.side == "enemy" and self.frontAnim
      if type(fa) == "table" and type(fa.runner) == "table" and type(MonAnim) == "table" then
        local langsam = MonAnim.new(fa.runner.data, "battleSlow")
        if langsam then fa.runner = langsam end
      end
      local art = after.mon and after.mon.species
      local frames = art and type(Sound.waitFramesFor) == "function" and Sound.waitFramesFor("cry:" .. tostring(art), 0)
      local warten
      if type(fa) == "table" then
        warten = NACH_ANIMATION[lage]
      elseif type(frames) == "number" and frames > 0 and NACHLAUF[lage] then
        warten = frames + NACHLAUF[lage]
      end
      if warten then
        local hud = after.side == "enemy" and "showEnemyHud" or "showPlayerHud"
        local leer = after.side == "player" and LEER or nil
        self[hud] = false
        self.messageDelay = math.max(self.messageDelay or 0, warten + (leer or 0))
        wartet[self] = { hud = hud, frames = warten, leer = leer }
      end
      return unpack(erg)
    end
    -- Kristall bewegt das Frontbild des Gegners beim Herausschicken (AnimateFrontpic); die Wartezeit beginnt erst danach.
    -- Spieler: LEER Frames vor dem Ende Statusleiste an und Kasten leer (UpdatePlayerHUD, EmptyBattleTextbox).
    local alt_update = BS.update
    BS.update = function(self, ...)
      local w = wartet[self]
      if w and w.hud == "showEnemyHud" and self.frontAnim then
        self.messageDelay = math.max(self.messageDelay or 0, w.frames)
      elseif w and w.leer and (self.messageDelay or 0) <= w.leer then
        w.leer = nil
        self[w.hud] = true
        self.message = nil
      end
      return alt_update(self, ...)
    end
    local Strings = require("src.core.Strings")
    BS.advanceQueue = function(self, ...)
      local w = wartet[self]
      if w then
        wartet[self] = nil
        self[w.hud] = true
      end
      local ev = type(self.queue) == "table" and self.queue[1]
      local erg = { alt_queue(self, ...) }
      if type(ev) == "table" and ev.kind == "send" and ev.side == "player" and ev.mon and self.battle
          and type(self.battle.monName) == "function"
          and ev.text == Strings("Go! %s!", self.battle:monName(ev.mon)) then
        self.messageTimer = 0
      end
      return unpack(erg)
    end
  end

  -- Gegner schickt ein Pokémon: vor dem Text löscht die ROM die Sprites (EnemySwitch: ClearSprites), die Ball-Anzeigen
  -- beider Teams verschwinden; der Port lässt sie bis zur Animation stehen.  BattleText_EnemySentOut endet mit „done“
  -- (kein Warten auf A), die Animation des Herausschickens folgt sofort; der Port hält die letzte Seite wie eine
  -- normale Meldung
  -- (src/ui/gen2/BattleState.lua advanceQueue bzw. nextPage, messageTimer = MESSAGE_FRAMES) → für das Ereignis „send“
  -- des Gegners auf der letzten Seite nicht warten (die Seiten davor rollen wie in der ROM mit A)
  local function gegner_schickt_einhaengen()
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    if not okb or type(BS) ~= "table" or type(BS.advanceQueue) ~= "function" or type(BS.nextPage) ~= "function" then
      return
    end
    local offen = setmetatable({}, { __mode = "k" })
    local function letzte_seite(self)
      if offen[self] and not self.messagePages then
        offen[self] = nil
        self.messageTimer = 0
      end
    end
    local alt_queue, alt_seite = BS.advanceQueue, BS.nextPage
    BS.advanceQueue = function(self, ...)
      local ev = type(self.queue) == "table" and self.queue[1]
      offen[self] = nil
      local erg = { alt_queue(self, ...) }
      if type(ev) == "table" and ev.kind == "send" and ev.side == "enemy" and ev.text then
        if type(self.ballRows) == "table" then self.ballRows.player, self.ballRows.enemy = false, false end
        offen[self] = true
        letzte_seite(self)
      end
      return unpack(erg)
    end
    BS.nextPage = function(self, ...)
      local erg = { alt_seite(self, ...) }
      letzte_seite(self)
      return unpack(erg)
    end
  end

  -- Ball im Kampf gegen ein wildes Pokémon: die ROM schreibt vor dem Wurf „<SPIELER> setzt / <BALL> ein.“
  -- (PokeBallEffect: ReturnToBattle_UseBall, dann ItemUsedText per PrintText), der Kasten bleibt während der ganzen
  -- Wurf-Animation stehen, bis die Fang-Meldung ihn neu beschreibt; der Port wirft ohne Text und leert den Kasten
  -- (src/ui/gen2/BattleState.lua useItem: self.message = nil), auch in der Fang-Vorführung auf Route 29 → nach dem
  -- Wurf die Meldung setzen: BattleState:update tippt sie zuerst aus (syncTyper vor stepAnim), dann läuft die
  -- Animation; messageTimer 0, weil der Text ohne prompt endet.
  local function ballwurf_text_einhaengen()
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    if not okb or type(BS) ~= "table" or type(BS.useItem) ~= "function" then return end
    local Strings = require("src.core.Strings")
    local TextBox = require("src.render.TextBox")
    local alt = BS.useItem
    BS.useItem = function(self, itemId, ...)
      local wurf_vorher = self.ballThrow
      local erg = { alt(self, itemId, ...) }
      local items = self.game and self.game.data and self.game.data.items
      local def = items and items[itemId]
      if def and def.pocket == "BALL" and self.ballThrow ~= wurf_vorher and self.anim
          and self.battle and self.battle.wild then
        self.message = TextBox.substitute(self.game, Strings("{PLAYER} used the\n%s.", def.name or tostring(itemId)))
        self.messageTimer = 0
      end
      return unpack(erg)
    end
  end

  -- Fang-Vorführung (Route 29, BATTLETYPE_TUTORIAL), vier Stellen wie in der DE-ROM:
  --   Ball-Anzeige – „Ein wildes …!“ zeigt das Team des Spielers (ShowPlayerMonsRemaining liest wPartyCount, die
  --     Vorführung tauscht nur den Namen); der Port gibt dem Kampf ein leeres Team (World:startCatchTutorial
  --     party = {}) und zeichnet sechs leere Bälle.  Mit dem Kampfmenü sind die Bälle in der ROM fort, im Port
  --     bleiben sie bis zum Kampfende.
  --   Kampfmenü – nach „Ein wildes …!“ leert die ROM den Kasten, die Statusleiste des Gegners steht 46 Frames allein,
  --     dann erst kommt das Menü; der Port öffnet das Menü sofort über dem alten Text (BattleState:advanceQueue
  --     „BattleMenu's tutorial arm“) → eigene Wartephase vor dem Menü, Kasten leer.
  --   Takt – die DUDE-Eingaben (DudeAutoInput_DownA/_RightA) laufen in der ROM durch Menü und BEUTEL, die dabei
  --     sichtbar sind; der Port spielt sie ohne Leerlauf ab (AutoInput:skipIdle), Menü und BEUTEL stehen nur
  --     1–2 Frames.  Gemessen an der DE-ROM (Textspur, Frame für Frame): Menü 28 Frames auf KMPF, 25 auf BEUTEL; danach
  --     10 Frames weiß, BEUTEL (ITEMS) 69, (BÄLLE) 48, 33 Frames weiß, dann der Kampfbildschirm → eigene
  --     Eingabefolgen mit diesen Abständen, im Takt der Frames.
  --   Weiß – vor und nach dem BEUTEL ist der Schirm weiß (der Port wechselt sofort) → BEUTEL der Vorführung zeigt
  --     erst 10 Frames Weiß und hält nach der Wahl 33 Frames Weiß, bevor der Wurf beginnt.
  local function fangvorfuehrung_einhaengen()
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    local okt, Tut = G.port_modul("src.core.gen2.CatchTutorial")
    local okp, PackMenu = G.port_modul("src.ui.gen2.PackMenu")
    local oka, AutoInput = G.port_modul("src.core.gen2.AutoInput")
    if not (okb and okt and okp and oka) or type(BS) ~= "table" or type(Tut) ~= "table" or type(PackMenu) ~= "table"
        or type(AutoInput) ~= "table" or type(Tut.rearm) ~= "function" or type(BS.drawPlayerHud) ~= "function"
        or type(BS.dudeInput) ~= "function" or type(PackMenu.new) ~= "function" then
      return
    end
    local N, A, RECHTS, RUNTER = AutoInput.NO_INPUT, AutoInput.PAD_A, AutoInput.PAD_RIGHT, AutoInput.PAD_DOWN
    if not (N and A and RECHTS and RUNTER) then return end
    local WEISS_VOR, WEISS_NACH, LEER_VOR_MENUE, VOR_MENUE = 10, 33, 46, "dgm-vor-menue"
    local FOLGE = {
      [Tut.MENU_STREAM] = { N, 26, RUNTER, 0, N, 23, A, 0, N, 0xff },
      [Tut.PACK_STREAM] = { N, 77, RECHTS, 0, N, 46, A, 0, N, 0xff },
    }
    local alt_rearm = Tut.rearm
    Tut.rearm = function(ring, stream, input, skipIdle)
      local f = FOLGE[stream]
      if not f then return alt_rearm(ring, stream, input, skipIdle) end
      if not (ring and ring.isActive and ring:isActive()) then return false end
      return ring:start(f, input) and true or false
    end
    local alt_dude, alt_bs_update = BS.dudeInput, BS.update
    BS.dudeInput = function(self, stream, ...)
      if self.tutorial and stream == Tut.MENU_STREAM and not self.dgm_menu_frei then
        if type(self.ballRows) == "table" then self.ballRows.player, self.ballRows.enemy = false, false end
        self.message, self.messageTimer = nil, 0
        self.phase, self.dgm_vor_menue = VOR_MENUE, LEER_VOR_MENUE
        return true
      end
      return alt_dude(self, stream, ...)
    end
    BS.update = function(self, ...)
      if self.phase ~= VOR_MENUE then return alt_bs_update(self, ...) end
      self.dgm_vor_menue = self.dgm_vor_menue - 1
      if self.dgm_vor_menue > 0 then return end
      self.phase, self.dgm_menu_frei = "menu", true
      alt_dude(self, Tut.MENU_STREAM, nil, true)
    end
    local alt_hud = BS.drawPlayerHud
    BS.drawPlayerHud = function(self, ...)
      local b = self.battle
      local team = self.tutorial and b and self.game and self.game.save and self.game.save.party
      if not team then return alt_hud(self, ...) end
      local leer = b.party
      b.party = team
      local erg = { pcall(alt_hud, self, ...) }
      b.party = leer
      if not erg[1] then error(erg[2], 0) end
      return unpack(erg, 2)
    end
    local alt_new, alt_update, alt_panel = PackMenu.new, PackMenu.update, PackMenu.drawPanel
    PackMenu.new = function(game, opts, ...)
      local self = alt_new(game, opts, ...)
      if type(self) == "table" and type(opts) == "table" and opts.tutorial then
        self.dgm_weiss = WEISS_VOR
        local function spaeter(fn)
          if type(fn) ~= "function" then return fn end
          return function(...)
            local args = { ... }
            self.dgm_weiss, self.dgm_danach = WEISS_NACH, function() return fn(unpack(args)) end
          end
        end
        self.onChoose, self.onClose = spaeter(self.onChoose), spaeter(self.onClose)
      end
      return self
    end
    PackMenu.update = function(self, ...)
      if (self.dgm_weiss or 0) > 0 then
        self.dgm_weiss = self.dgm_weiss - 1
        if self.dgm_weiss == 0 and self.dgm_danach then
          local fn = self.dgm_danach
          self.dgm_danach = nil
          return fn()
        end
        return
      end
      return alt_update(self, ...)
    end
    PackMenu.drawPanel = function(self, ...)
      if (self.dgm_weiss or 0) > 0 then
        love.graphics.setColor(1, 1, 1, 1)
        love.graphics.rectangle("fill", 0, 0, 160, 144)
        return
      end
      return alt_panel(self, ...)
    end
  end

  -- Level in den Kampf-Statusleisten: ohne Geschlecht rückt die ROM das Level eine Spalte nach links (DrawPlayerHUD/
  -- DrawEnemyHUD: „ld a, b / cp " " / jr nz / dec hl“ vor PrintLevel, in der DE-ROM gleich); der Port setzt es immer an
  -- dieselbe Spalte (src/ui/gen2/BattleState.lua drawEnemyHud 6,1 bzw. drawPlayerHud 14,8)
  local function kampf_level_einhaengen()
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    if not okb or type(BS) ~= "table" or type(BS.genderSymbol) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    for name, seite in pairs({ drawEnemyHud = "enemy", drawPlayerHud = "player" }) do
      local alt = BS[name]
      if type(alt) == "function" then
        BS[name] = function(self, ...)
          local mon = type(self.activeMon) == "function" and self:activeMon(seite)
            or (self.battle and self.battle[seite])
          if not mon or self:genderSymbol(mon) then return alt(self, ...) end
          local pt = Chrome.printThrough
          Chrome.printThrough = function(text, tx, ty, ...)
            if type(text) == "string" and text:sub(1, 4) == "<LV>" then tx = tx - 1 end
            return pt(text, tx, ty, ...)
          end
          return danach(function() Chrome.printThrough = pt end, alt, self, ...)
        end
      end
    end
  end

  -- Frontbild des Gegners, Größe 6×6: PadFrontpic (engine/gfx/load_pics.asm) füllt die 7×7-Fläche spaltenweise und
  -- setzt vor das Bild eine leere Spalte – es steht eine Kachel weiter rechts; der Port mittelt die Breite
  -- (src/ui/gen2/BattleState.lua drawPic, floor((56 - w) / 2) = 4 Pixel).  5×5 stimmt bereits (8 Pixel) → für
  -- schmalere Bilder die Spalte des Kastens so verschieben, dass der Abstand 8 Pixel beträgt (DE-Läufe: SNIEBEL,
  -- NACHTARA 4 Pixel zu weit links)
  local function frontbild_einhaengen()
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    if not okb or type(BS) ~= "table" or type(BS.drawPic) ~= "function" or type(BS.pic) ~= "function"
        or type(BS.ENEMY_PIC_TILE_X) ~= "number" then
      return
    end
    local alt = BS.drawPic
    BS.drawPic = function(self, mon, back, ...)
      if back or self.showEnemyTrainer then return alt(self, mon, back, ...) end
      local ok, image = pcall(self.pic, self, mon, back)
      local w = ok and image and image.getWidth and image:getWidth()
      local x0 = BS.ENEMY_PIC_TILE_X
      if type(w) ~= "number" or w >= 56 or math.floor((56 - w) / 2) == 8 then return alt(self, mon, back, ...) end
      BS.ENEMY_PIC_TILE_X = x0 + (8 - math.floor((56 - w) / 2)) / 8
      return danach(function() BS.ENEMY_PIC_TILE_X = x0 end, alt, self, mon, back, ...)
    end
  end

  -- Kampfmenü nach dem DE-Layout: der Port setzt den Kasten fest an Spalte 8 (Wettbewerb 2) mit Abstand 6 (12);
  -- die DE-ROM an Spalte 4 mit Abstand 7 (Wettbewerb 3 / 8), sonst überlappen „BEUTEL“ und „FLUCHT“.  Während
  -- drawBottom im Menü werden Kasten, Cursor und Beschriftungen auf die DE-Spalten umgesetzt (daten.kampfmenue).
  local function kampfmenue_einhaengen(km)
    if type(km) ~= "table" or not km.normal then return end
    local ok, BS = G.port_modul("src.ui.gen2.BattleState")
    if not ok or type(BS) ~= "table" or type(BS.drawBottom) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local original = BS.drawBottom
    BS.drawBottom = function(self, ox, ...)
      if self.phase ~= "menu" then return original(self, ox, ...) end
      local de = self.contest and km.wettbewerb or km.normal
      if not de then return original(self, ox, ...) end
      local o = ox or 0
      local en_x = (self.contest and 2 or 8) + o
      local en_ab = self.contest and 12 or 6
      local de_x = de.x + o
      local function spalte(tx)
        local rel = tx - en_x - 2
        if rel >= 0 and rel % en_ab == 0 and rel / en_ab <= 1 then
          return de_x + 2 + (rel / en_ab) * de.abstand
        end
        return nil
      end
      local box, cur, pr = Chrome.box, Chrome.cursorThrough, Chrome.printThrough
      Chrome.box = function(tx, ty, tw, th, ...)
        if ty == 12 and tx == en_x and th == 6 then return box(de_x, ty, tw + tx - de_x, th, ...) end
        return box(tx, ty, tw, th, ...)
      end
      Chrome.cursorThrough = function(tx, ty, ...)
        local neu = (ty == 14 or ty == 16) and spalte(tx + 1)
        return cur(neu and neu - 1 or tx, ty, ...)
      end
      Chrome.printThrough = function(text, tx, ty, ...)
        local neu = (ty == 14 or ty == 16) and spalte(tx)
        return pr(text, neu or tx, ty, ...)
      end
      danach(function() Chrome.box, Chrome.cursorThrough, Chrome.printThrough = box, cur, pr end,
        original, self, ox, ...)
    end
  end

  -- Kampf-HUD des Spielers: die ROM druckt die KP mit PrintNum in zwei 3er-Feldern („ 42/ 42“ ab Spalte 11), der Port
  -- rückt „42/42“ bündig an Spalte 18 (BattleState:drawPlayerHud) → Felder wie im Original
  local function kampf_kp_einhaengen()
    local okb, BS = G.port_modul("src.ui.gen2.BattleState")
    if not okb or type(BS) ~= "table" or type(BS.drawPlayerHud) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local alt = BS.drawPlayerHud
    BS.drawPlayerHud = function(self, ...)
      local pr = Chrome.printRightThrough
      Chrome.printRightThrough = function(text, tx, ty, ...)
        local a, b
        if type(text) == "string" then a, b = text:match("^(%d+)/(%d+)$") end
        if a and tx == 18 and ty == 10 and #a <= 3 and #b <= 3 then
          text = ("%3d/%3d"):format(tonumber(a), tonumber(b))
        end
        return pr(text, tx, ty, ...)
      end
      return danach(function() Chrome.printRightThrough = pr end, alt, self, ...)
    end
  end

  -- ================================================================ 6. Haken: Pokédex, Status, Ruhmeshalle

  -- Pokédex-Optionen: Beschreibung unter jedem Modus (PokedexMenu.OPTION_MODES[i].lines) aus der DE-ROM
  local function dexmodi_einhaengen(dm)
    local _, PM = G.port_modul("src.ui.gen2.PokedexMenu")
    -- Fensterköpfe „ OPTIONEN “ / „ SUCHE “: im DE-Code läuft der Text bis zur Abschluss-Kachel $3C durch; der
    -- Port setzt $3C fest auf Spalte 9 (Länge des englischen „ OPTION “) → hinter den tatsächlichen Text setzen
    local kopf_ende
    local alt_text, alt_tile = PM.text, PM.tile
    PM.text = function(self, str, tx, ty, ...)
      -- Beschreibung der Modi: die zweite Zeile folgt in der DE-ROM nach <NEXT> zwei Zeilen tiefer (Zeilen 14/16),
      -- der Port setzt sie auf Zeile 15 (PokedexMenu:drawOption)
      if tx == 1 and ty == 15 and self.view == "option" then ty = 16 end
      -- Größe/Gewicht: die DE-ROM druckt den Dezimalpunkt von PrintNum („0.5m“, „7.9kg“), der Port ein Komma
      if type(str) == "string" and str:match("^%d+,%d$") then str = str:gsub(",", ".") end
      if tx == 1 and ty == 1 and type(str) == "string" then
        local _, n = str:gsub("[^\128-\191]", "")
        kopf_ende = 1 + n
      end
      return alt_text(self, str, tx, ty, ...)
    end
    PM.tile = function(self, id, tx, ty, ...)
      if id == 0x3c and ty == 1 and tx == 9 and kopf_ende and kopf_ende >= 2 then tx = kopf_ende end
      return alt_tile(self, id, tx, ty, ...)
    end
    if type(dm) ~= "table" or not next(dm) then return end
    for i, t in pairs(dm) do
      local eintrag = PM.OPTION_MODES and PM.OPTION_MODES[i]
      if eintrag then
        local zeilen = {}
        for z in (t .. "\n"):gmatch("(.-)\n") do zeilen[#zeilen + 1] = z end
        eintrag.lines = zeilen
      end
    end
  end

  -- Pokédex-Suche: das Typ-Rad läuft in der DE-ROM (wie im Original überhaupt) in der Reihenfolge der Such-Tafel
  -- (NORMAL, FEUER, WASSER, …), der Port in der von data/types/names.asm (NORMAL, KAMPF, …); die Namen stehen als
  -- 8 Zeichen breite Felder ab Spalte 9 („  ----  “, „ FEUER  “, „PFLANZE “), der Port setzt den bloßen Typnamen
  -- auf Spalte 10 und „-----“ für keinen Typ.  Dazu das Such-OBJ der ROM (der Port zeichnet keins, daten.suchbild).
  local SUCHTYPEN = { "NORMAL", "FIRE", "WATER", "GRASS", "ELECTRIC", "ICE", "FIGHTING", "POISON", "GROUND", "FLYING",
    "PSYCHIC", "BUG", "ROCK", "GHOST", "DRAGON", "DARK", "STEEL" }
  local function dexsuche_einhaengen(suchtafel, bild)
    if type(suchtafel) ~= "table" or not suchtafel[0] then return end
    local okp, PM = G.port_modul("src.ui.gen2.PokedexMenu")
    if not okp or type(PM) ~= "table" or type(PM.SEARCH_TYPES) ~= "table" or #PM.SEARCH_TYPES ~= #SUCHTYPEN
        or type(PM.drawSearch) ~= "function" then
      return
    end
    for i, t in ipairs(SUCHTYPEN) do PM.SEARCH_TYPES[i] = t end
    local alt = PM.drawSearch
    PM.drawSearch = function(self, ...)
      local tx = PM.text
      local namen = {}
      for slot = 1, 2 do namen[slot] = self:searchTypeName(slot) end
      PM.text = function(s, str, x, y, ...)
        if x == 10 and (y == 4 or y == 6) and str == namen[y == 4 and 1 or 2] then
          local feld = suchtafel[(self.searchType or {})[y == 4 and 1 or 2] or 0]
          if feld then return tx(s, feld, 9, y, ...) end
        end
        return tx(s, str, x, y, ...)
      end
      local erg = { pcall(alt, self, ...) }
      PM.text = tx
      if not erg[1] then error(erg[2], 0) end
      if type(bild) == "table" and type(bild.pix) == "string" and #bild.pix == 576 then
        if bild.img == nil then
          local okb, img = pcall(obj_bild, bild.pix, 24, 24)
          bild.img = okb and img or false
        end
        if bild.img then
          local GbcPalette = require("src.render.GbcPalette")
          local Gr = love.graphics
          Gr.setColor(1, 1, 1, 1)
          if GbcPalette.available() and type(bild.pal) == "table" then
            GbcPalette.with(bild.pal, function() Gr.draw(bild.img, bild.x or 64, bild.y or 72) end)
          else
            Gr.draw(bild.img, bild.x or 64, bild.y or 72)
          end
        end
      end
      return unpack(erg, 2)
    end
  end

  -- Pokédex-Optionen: die ROM stellt den Pfeil beim Öffnen auf die erste Zeile, der Port auf den aktuellen Modus
  -- (PokedexMenu:update, Öffnen mit SELECT) – Rezept dexoption_oben
  local function dexoption_einhaengen(an)
    if an ~= true then return end
    local okp, PM = G.port_modul("src.ui.gen2.PokedexMenu")
    if not okp or type(PM) ~= "table" or type(PM.update) ~= "function" then return end
    local alt = PM.update
    PM.update = function(self, ...)
      local vorher = self.view
      local erg = { alt(self, ...) }
      if vorher ~= "option" and self.view == "option" then self.optionIndex = 1 end
      return unpack(erg)
    end
  end

  -- Pokédex-Liste (PokedexMenu:rebuild): die ROM führt im A-Z-Modus nur gesehene POKéMON (Pokedex_ABCMode überspringt
  -- ungesehene) und endet in NEU/ALT beim letzten gesehenen (wDexListingEnd); der Port listet immer alle 251
  local function dexliste_einhaengen()
    local okp, PM = G.port_modul("src.ui.gen2.PokedexMenu")
    if not okp or type(PM) ~= "table" or type(PM.rebuild) ~= "function" or type(PM.mode) ~= "function" then return end
    local alt = PM.rebuild
    PM.rebuild = function(self, ...)
      local erg = { alt(self, ...) }
      local rows = self.rows
      if type(rows) == "table" and #rows > 0 then
        local neu = {}
        if self:mode() == "A-Z" then
          for _, r in ipairs(rows) do if r.seen then neu[#neu + 1] = r end end
        else
          local letzte = 0
          for i, r in ipairs(rows) do if r.seen then letzte = i end end
          for i = 1, letzte do neu[i] = rows[i] end
        end
        if #neu > 0 then
          self.rows = neu
          self.index = math.max(1, math.min(self.index or 1, #neu))
          if type(self.ensureVisible) == "function" then self:ensureVisible() end
        end
      end
      return unpack(erg)
    end
  end

  -- Statusseite 2 (SummaryMenu greenPlacements): getragenes Item auf der Spalte der DE-ROM (Gold/Silber DE 8 statt 6)
  -- und „AP“ als die zwei fetten Kacheln der Status-Grafik wie im Original, nicht als Schrift
  local function statusseite_einhaengen(st)
    if type(st) ~= "table" or not st.item_x then return end
    local okm, SM = G.port_modul("src.ui.gen2.SummaryMenu")
    if not okm or type(SM) ~= "table" or type(SM.greenPlacements) ~= "function"
        or type(SM.drawPlacements) ~= "function" then
      return
    end
    local Strings = require("src.core.Strings")
    local alt_green = SM.greenPlacements
    SM.greenPlacements = function(self, ...)
      local liste = alt_green(self, ...)
      for _, e in ipairs(type(liste) == "table" and liste or {}) do
        if e.x == 6 and e.y == st.item_y then e.x = st.item_x end
        if e.x == 12 and e.text == Strings("PP") then e.ap = true end
      end
      return liste
    end
    local alt_draw = SM.drawPlacements
    SM.drawPlacements = function(self, liste, palette, ...)
      local sheet = type(st.ap) == "table" and type(self.statsTiles) == "function" and self:statsTiles()
      if not (sheet and sheet.quads and sheet.quads[st.ap[1]] and sheet.quads[st.ap[2]]) then
        return alt_draw(self, liste, palette, ...)
      end
      local rest = {}
      for _, e in ipairs(liste or {}) do
        if e.ap then
          self:pageTile(st.ap[1], e.x, e.y, palette)
          self:pageTile(st.ap[2], e.x + 1, e.y, palette)
        else
          rest[#rest + 1] = e
        end
      end
      return alt_draw(self, rest, palette, ...)
    end
  end

  -- Statusbildschirm, Bild oben links (SummaryMenu:drawPicBlock): die ROM setzt den 7×7-Block gespiegelt
  -- (stats_screen.asm: wBoxAlignment = 1 vor PrepMonFrontpic, das POKéMON schaut nach rechts); der Port zeichnet ihn
  -- ungespiegelt (Rezept status_spiegeln)
  local function statusbild_einhaengen(an)
    if an ~= true then return end
    local okm, SM = G.port_modul("src.ui.gen2.SummaryMenu")
    if not okm or type(SM) ~= "table" or type(SM.drawPicBlock) ~= "function" then return end
    local alt = SM.drawPicBlock
    SM.drawPicBlock = function(...)
      local Gr = love.graphics
      Gr.push()
      Gr.translate(7 * 8, 0)
      Gr.scale(-1, 1)
      return danach(function() Gr.pop() end, alt, ...)
    end
  end

  -- Ruhmeshalle, Speicher-Bild: vor dem Eintrag läuft in der ROM HallOfFame_FadeOutMusic (engine/events/halloffame.asm):
  -- Musik aus, FadeOutToWhite, dann InitDisplayForHallOfFame (engine/movie/init_hof_credits.asm) – leerer Schirm,
  -- _SavingRecordText („SPEICHERN…“) mit PrintText bei weißen Paletten, SetPalettes, 100 Frames; danach sichert
  -- HallOfFame und AnimateHallOfFame beginnt mit leerem Schirm.  Der Port springt vom Heilgerät sofort in die
  -- Bildfolge (src/world/gen2/World.lua hallOfFame) → davor ein eigener Zustand mit diesen Bildern, Längen an der
  -- DE-ROM gemessen (Bilder alle 4 Frames): Überblenden 8, weiß 52, „SPEICHERN…“ 140, weiß 16 Frames.  Im weißen
  -- Abschnitt tippt PrintText den Kasten unsichtbar (Paletten weiß), je Zeichen 3 Frames bis zum Ende des Abschnitts.
  local function hof_speichern_einhaengen(text)
    if type(text) ~= "string" then return end
    local okw, World = G.port_modul("src.world.gen2.World")
    local okc, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local okt, CommonText = G.port_modul("src.core.gen2.CommonText")
    local okm, Music = G.port_modul("src.core.Music")
    if not (okw and okc and okt) or type(World) ~= "table" or type(World.hallOfFame) ~= "function" then return end
    local seiten = CommonText.pages(G.ohne_ende(text))
    local zeilen = type(seiten) == "table" and seiten[1]
    if type(zeilen) ~= "table" then return end
    local WEISS = { { 255, 255, 255 }, { 255, 255, 255 }, { 255, 255, 255 }, { 255, 255, 255 } }
    -- Farbe 0 der Paletten nach SetPalettes (DE-ROM: 30, 28, 26 in 5 Bit)
    local PAPIER = { { 247, 230, 214 }, { 247, 230, 214 }, { 247, 230, 214 }, { 247, 230, 214 } }
    local BLENDE, WEISS1, TEXT, WEISS2 = 8, 60, 200, 216
    local zeichen = {}
    for c in zeilen[1]:gmatch("[^\128-\191][\128-\191]*") do zeichen[#zeichen + 1] = c end
    local TEXTLAENGE = math.min(#zeichen, 16)
    local alt = World.hallOfFame
    World.hallOfFame = function(self, onDone, ...)
      local game = self.game
      if not (game and game.stack and game.save) then return alt(self, onDone, ...) end
      local rest = { ... }
      local welt = self
      local z = { n = 0, isOpaque = false }
      function z.update()
        z.n = z.n + 1
        if z.n >= BLENDE then z.isOpaque = true end
        if z.n >= WEISS2 and not z.fertig then
          z.fertig = true
          if game.stack:top() == z then game.stack:pop() end
          alt(welt, onDone, unpack(rest))
        end
      end
      function z.draw()
        Chrome.withClip(function()
          local Gr = love.graphics
          local tippen = z.n >= WEISS1 - 3 * TEXTLAENGE and z.n < WEISS1
          if z.n < BLENDE then
            -- FadeOutToWhite: die Karte bleibt darunter, in zwei Stufen zu Weiß
            Gr.setColor(1, 1, 1, z.n < BLENDE / 2 and 0.25 or 0.75)
            Gr.rectangle("fill", 0, 0, 160, 144)
          elseif z.n >= WEISS1 and z.n < TEXT then
            Chrome.paletteFill(0, 0, 160, 144, PAPIER)
            Chrome.box(0, 12, 20, 6)
            for i = 1, math.min(#zeilen, 2) do Chrome.print(zeilen[i], 1, 12 + i * 2) end
          else
            Chrome.paletteFill(0, 0, 160, 144, WEISS)
            if tippen then
              local k = math.floor((z.n - (WEISS1 - 3 * TEXTLAENGE)) / 3) + 1
              Chrome.paletteBox(0, 12, 20, 6, WEISS)
              Chrome.printThrough(table.concat(zeichen, "", 1, math.min(k, #zeichen)), 1, 14, WEISS)
            end
          end
          Gr.setColor(1, 1, 1, 1)
        end)
      end
      -- HallOfFame_FadeOutMusic: wMusicFade 10, ohne Folgestück
      if okm and type(Music) == "table" and type(Music.fadeOut) == "function" then pcall(Music.fadeOut, 10) end
      game.stack:push(z)
      return true
    end
  end

  -- Ruhmeshalle: der Port schreibt hinter „<ID>№“ fest den „/“ der EN-ROM (src/ui/gen2/HallOfFame.lua monPlacements/
  -- playerPlacements); die DE-ROM setzt dort „.“ → Zeichen aus der DE-ROM (daten.hof_trenner)
  local function ruhmeshalle_einhaengen(trenner)
    if type(trenner) ~= "string" then return end
    local okh, HoF = G.port_modul("src.ui.gen2.HallOfFame")
    if not okh or type(HoF) ~= "table" then return end
    for _, name in ipairs({ "monPlacements", "playerPlacements" }) do
      local alt = HoF[name]
      if type(alt) == "function" then
        HoF[name] = function(...)
          local out = alt(...)
          for _, e in ipairs(type(out) == "table" and out or {}) do
            if type(e) == "table" and e.text == "<ID>№/" then e.text = "<ID>№" .. trenner end
          end
          return out
        end
      end
    end
  end

  -- ================================================================ 7. Haken: Tastaturen und Brief

  -- Tastaturen nach der DE-ROM (daten.tasten): die Tafeln des Namensbildschirms (src/ui/gen2/NamingScreen.lua
  -- NAME_INPUT_*/BOX_INPUT_*) und des Briefs (src/ui/gen2/MailCompose.lua MAIL_INPUT_*) an Ort und Stelle ersetzen.
  -- Die Umschaltzeile steht in DE an anderen Spalten („klein LÖSCH ENDE“: Wörter ab 0/6/12, EN „lower  DEL   END“
  -- 0/7/13) → Beschriftungen (und beim Brief den Cursor, der eine Spalte links davon steht) umsetzen.
  -- Der Namensbildschirm zählt, löscht und zeichnet Bytes (#self.text); Ä Ö Ü ä ö ü ß sind zwei Bytes, <PK> vier →
  -- nach Zeichen (Font.split) zählen, löschen und zeichnen, wie die DE-ROM je Zeichen ein Byte belegt.  Ebenso der
  -- Brief (Mail.characters zählt UTF-8-Zeichen, <PK>/<MN>/<PO>/<KE> sind dort vier Zeichen).
  local NAME_EN_SPALTEN = { 2, 9, 15 }    -- NamingScreen.lua BOTTOM_LABEL_TX = 2 + EN-Wortanfänge
  local BRIEF_EN_SPALTEN = { 1, 8, 14 }   -- MailCompose.lua BOTTOM_LABEL_TX = 1 + EN-Wortanfänge
  local function tasten_einhaengen(ta)
    if type(ta) ~= "table" then return end
    local Font = require("src.render.Font")
    -- Font.split zerlegt das Makro „#“ in die vier Glyphen von „POKé“ (vier Spannen mit demselben from) → eine Spanne
    -- je Quelltext-Stelle, sonst würde „#“ beim Zählen, Löschen und Kürzen (Mail.trim) vervielfacht
    local function zeichen(text)
      local aus, letzte = {}, nil
      text = text or ""
      for _, sp in ipairs(Font.split(text)) do
        if sp.from ~= letzte then aus[#aus + 1] = text:sub(sp.from, sp.to) end
        letzte = sp.from
      end
      return aus
    end
    local function setze(ziel, quelle)
      if type(ziel) ~= "table" or type(quelle) ~= "table" or type(quelle.zeilen) ~= "table" then return end
      for i = #ziel, 1, -1 do ziel[i] = nil end
      for i, z in ipairs(quelle.zeilen) do ziel[i] = kopie(z) end
    end
    local function umsetzen(en, de, rand)
      local t = {}
      for i = 1, 3 do t[en[i]] = rand + de.spalten[i] end
      return t
    end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    -- Profilnamen der Mod-Verwaltung gibt der Port über die Gen-1-Tastatur ein (src/ui/NamingScreen.lua): deren
    -- Umschaltzelle „lower case“/„UPPER CASE“ bekommt das Wort der DE-Umschaltzeile („klein“/„GROß“)
    if ta.name_gross and ta.name_klein and (ta.name_gross.wort or "") ~= "" and (ta.name_klein.wort or "") ~= "" then
      G.romliterale_einhaengen({ [G.pruefsumme("lower case")] = ta.name_gross.wort,
        [G.pruefsumme("UPPER CASE")] = ta.name_klein.wort })
    end
    local okn, NS = G.port_modul("src.ui.gen2.NamingScreen")
    if okn and type(NS) == "table" and ta.name_gross and ta.box_gross then
      setze(NS.NAME_INPUT_UPPER, ta.name_gross)
      setze(NS.NAME_INPUT_LOWER, ta.name_klein)
      setze(NS.BOX_INPUT_UPPER, ta.box_gross)
      setze(NS.BOX_INPUT_LOWER, ta.box_klein)
      local gross, klein = umsetzen(NAME_EN_SPALTEN, ta.name_gross, 2), umsetzen(NAME_EN_SPALTEN, ta.name_klein, 2)
      if type(NS.drawPanel) == "function" then
        local alt = NS.drawPanel
        NS.drawPanel = function(self, ...)
          local unten = self:keyboardTop() + self:bottomRow() * 2
          local spalte = self.lower and klein or gross
          local pt = Chrome.printThrough
          Chrome.printThrough = function(text, tx, ty, ...)
            if ty == unten and spalte[tx] then tx = spalte[tx] end
            return pt(text, tx, ty, ...)
          end
          return danach(function() Chrome.printThrough = pt end, alt, self, ...)
        end
      end
      NS.addCharacter = function(self, ch)
        if not ch then return end
        if #zeichen(self.text) >= self.maxLength then return end
        self.text = self.text .. ch
      end
      NS.deleteCharacter = function(self)
        local z = zeichen(self.text)
        if #z == 0 then return end
        self.text = table.concat(z, "", 1, #z - 1)
      end
      if type(NS.update) == "function" then
        -- Nach dem letzten freien Platz springt der Cursor auf ENDE (NamingScreen.update, Byte-Zähler): erst, wenn
        -- wirklich alle Zeichen belegt sind
        local alt = NS.update
        NS.update = function(self, ...)
          local text, zeile, spalte = self.text, self.row, self.col
          local erg = { alt(self, ...) }
          if type(self.text) == "string" and #self.text > #(text or "") and self.row == self:bottomRow()
              and zeile ~= self.row and #zeichen(self.text) < self.maxLength then
            self.row, self.col = zeile, spalte
          end
          return unpack(erg)
        end
      end
      NS.drawEntry = function(self, tx, ty)
        local Gr = love.graphics
        local z = zeichen(self.text)
        local pen = tx * 8
        for i = 1, self.maxLength do
          Gr.setColor(0, 0, 0, 1)
          if z[i] then
            Font.draw(z[i], pen, ty * 8)
          else
            local naechstes = i == #z + 1
            local glyph = naechstes and self.tiles.underLine or self.tiles.middleLine
            if glyph then
              Gr.draw(glyph, pen, ty * 8)
            else
              Gr.rectangle("fill", pen + 1, ty * 8 + (naechstes and 7 or 4), 6, 1)
            end
          end
          pen = pen + 8
        end
        Gr.setColor(1, 1, 1, 1)
      end
    end
    local okm, MC = G.port_modul("src.ui.gen2.MailCompose")
    if okm and type(MC) == "table" and ta.brief_gross and ta.brief_klein then
      setze(MC.MAIL_INPUT_UPPER, ta.brief_gross)
      setze(MC.MAIL_INPUT_LOWER, ta.brief_klein)
      local gross, klein = umsetzen(BRIEF_EN_SPALTEN, ta.brief_gross, 1), umsetzen(BRIEF_EN_SPALTEN, ta.brief_klein, 1)
      local cur_gross, cur_klein = {}, {}
      for en, de in pairs(gross) do cur_gross[en - 1] = de - 1 end
      for en, de in pairs(klein) do cur_klein[en - 1] = de - 1 end
      -- Rahmen-Cursor über NamingScreen:drawCursorBox (eigene Viertel-Quads je Brief-Bildschirm)
      local NS_box
      local okns, NSm = G.port_modul("src.ui.gen2.NamingScreen")
      if okns and type(NSm) == "table" and type(NSm.drawCursorBox) == "function" then
        local stellvertreter = setmetatable({}, { __mode = "k" })
        NS_box = function(self, tx, ty, breite)
          local st = stellvertreter[self]
          if not st then
            st = setmetatable({ tiles = self.tiles }, { __index = NSm })
            stellvertreter[self] = st
          end
          return st:drawCursorBox(tx, ty, breite)
        end
      end
      -- Eingabezeilen: die zweite Zeile steht in der ROM zwei Zeilen tiefer (<NEXT> rückt im Brief um zwei Zeilen
      -- vor, PlaceString ab 2,2), der Port setzt sie direkt unter die erste (MailCompose:drawEntryRow, ENTRY_Y + 1)
      if type(MC.drawEntryRow) == "function" then
        local alt_zeile = MC.drawEntryRow
        MC.drawEntryRow = function(self, chars, first, ty, ...)
          if ty == 3 then ty = 4 end
          return alt_zeile(self, chars, first, ty, ...)
        end
      end
      if type(MC.drawPanel) == "function" then
        local alt = MC.drawPanel
        MC.drawPanel = function(self, ...)
          local spalte = self.lower and klein or gross
          local cur = self.lower and cur_klein or cur_gross
          local unten = self.onBottomRow and self:onBottomRow()
          local unten_y   -- Zeile der Umschaltzeile: die Zeile, in der die erste Beschriftung steht
          local pr, cu, dr = Chrome.print, Chrome.cursor, love.graphics.draw
          Chrome.print = function(text, tx, ty, ...)
            if spalte[tx] and ty >= 17 then unten_y = ty; tx = spalte[tx] end
            return pr(text, tx, ty, ...)
          end
          Chrome.cursor = function(tx, ty, ...)
            if unten and ty == unten_y and cur[tx] then tx = cur[tx] end
            return cu(tx, ty, ...)
          end
          love.graphics.draw = function(d, x, y, ...)
            if unten and unten_y and d == self.tiles.cursor and y == unten_y * 8 and type(x) == "number"
                and cur[x / 8] then
              x = cur[x / 8] * 8
            end
            -- Cursor: in der ROM ein Rahmen um das Zeichen bzw. um das Wort der Umschaltzeile (dieselben Kacheln
            -- wie beim Namensbildschirm, NamingScreen:drawCursorBox), nicht die ganze Kachelvorlage links daneben
            if d == self.tiles.cursor and type(x) == "number" and type(y) == "number" and select("#", ...) == 0
                and NS_box then
              love.graphics.draw = dr
              local ok_box = pcall(NS_box, self, x / 8 + 1, y / 8, unten and 5 or 1)
              love.graphics.draw = dr
              if ok_box then return end
            end
            return dr(d, x, y, ...)
          end
          return danach(function() Chrome.print, Chrome.cursor, love.graphics.draw = pr, cu, dr end, alt, self, ...)
        end
      end
    end
    local okb, Mail = G.port_modul("src.core.gen2.Mail")
    if okb and type(Mail) == "table" and type(Mail.characters) == "function" then
      Mail.characters = function(text) return zeichen(text) end
    end
  end

  -- Brief schreiben (MailCompose): die ROM färbt den Rahmen oben mit der BG-Palette des Diploms (SCGB_DIPLOMA, dieselbe
  -- wie beim Namensbildschirm, NamingScreen:drawBackdrop) und zeigt oben links den Umschlag als OBJ
  -- (daten.briefsymbol); der Port zeichnet den Rahmen ohne Palette und keinen Umschlag
  local function brief_einhaengen(sym)
    local okm, MC = G.port_modul("src.ui.gen2.MailCompose")
    if not okm or type(MC) ~= "table" then return end
    local GbcPalette = require("src.render.GbcPalette")
    local function palette(self)
      local d = self.game and self.game.data and self.game.data.gen2Diploma
      return d and d.bgPalette
    end
    if type(MC.drawBackdrop) == "function" then
      local alt = MC.drawBackdrop
      MC.drawBackdrop = function(self, ...)
        local pal = palette(self)
        if not (pal and self.tiles and self.tiles.border and GbcPalette.available()) then return alt(self, ...) end
        local args = { ... }
        GbcPalette.with(pal, function() alt(self, unpack(args)) end)
      end
    end
    if type(sym) ~= "table" or type(sym.pix) ~= "string" or #sym.pix ~= 256 or type(MC.drawPanel) ~= "function" then
      return
    end
    local bild
    local function umschlag()
      if bild == nil then
        local ok, b = pcall(obj_bild, sym.pix, 16, 16)
        bild = ok and b or false
      end
      return bild or nil
    end
    local alt = MC.drawPanel
    MC.drawPanel = function(self, ...)
      local erg = { alt(self, ...) }
      local img = umschlag()
      if img then
        local Gr = love.graphics
        Gr.setColor(1, 1, 1, 1)
        if type(sym.pal) == "table" and GbcPalette.available() then
          GbcPalette.with(sym.pal, function() Gr.draw(img, 0, 0) end)
        else
          Gr.draw(img, 0, 0)
        end
      end
      return unpack(erg)
    end
  end

  -- ================================================================ 8. Startmenü und Mod-Verwaltung

  -- Startmenü: das Menü ist Port-Zusatz und bleibt wie im Port (… OPTION, MODS, QUIT mit Rückfrage), nur deutsch.  Die
  -- letzte Zeile heißt im Port „QUIT“ wie die Zeile zum Beenden des Käferwettbewerbs (src/ui/gen2/StartMenu.lua
  -- ITEMS und visibleItems, gleicher Quelltext im selben Kontext); der Katalog gibt „QUIT“ das „FERTIG“ der DE-ROM
  -- für den Wettbewerb → die normale Zeile bekommt hier „BEENDEN“.  Beschreibung und Rückfrage: zusatz.lua.
  local function startmenue_einhaengen()
    assert(type(mod.hooks) == "table" and type(mod.hooks.wrap) == "function", "mod.hooks:wrap fehlt")
    mod.hooks:wrap("ui.start_menu.items", function(weiter, game, items, ...)
      local aus = weiter(game, items, ...)
      for _, it in ipairs(type(aus) == "table" and aus or {}) do
        if type(it) == "table" and it.value == "quit" and it.translateLabel then
          it.label, it.translateLabel = "BEENDEN", false
        end
      end
      return aus
    end)
  end

  -- Startmenü unter einem offenen Fenster (z. B. Sichern): die ROM setzt beim Auswählen den hohlen
  -- Cursor ▷ (StartMenu .Select: PlaceHollowCursor), der Port zeichnet weiter ▶ (Chrome.List:draw) → solange das
  -- Startmenü nicht oben auf dem Stapel liegt, den Cursor hohl zeichnen
  local function startmenue_cursor_einhaengen()
    local oks, StartMenu = G.port_modul("src.ui.gen2.StartMenu")
    if not oks or type(StartMenu) ~= "table" or type(StartMenu.draw) ~= "function" then return end
    local _, Chrome = G.port_modul("src.ui.gen2.Chrome")
    local alt = StartMenu.draw
    StartMenu.draw = function(self, ...)
      local stack = self.game and self.game.stack
      if not (type(stack) == "table" and type(stack.top) == "function" and stack:top() ~= self) then
        return alt(self, ...)
      end
      local ct = Chrome.cursorThrough
      Chrome.cursorThrough = function(tx, ty, pal, invert, _hollow, ...) return ct(tx, ty, pal, invert, true, ...) end
      return danach(function() Chrome.cursorThrough = ct end, alt, self, ...)
    end
  end

  -- OPTION → MODS  -- Mod-Verwaltung (src/mods/ManagerState.lua, wie in Definitiv German Gen 1): ManagerState kürzt Zeilen vor dem
  -- Zeichnen auf 15 bzw. 17 Zeichen (drawTruncated); der Literaltausch beim Kodieren (zusatz.l) sähe dann nur den
  -- gekürzten englischen Text.  Deshalb hier schon Zeilenmodelle, Hinweise und Rückfragen übersetzen (dieselbe
  -- Tabelle) und Status-/Kategoriezeile der Detailseite aus den Angaben des Mods deutsch setzen.
  local DATEI_MV = "src/mods/ManagerState.lua"
  local PROFIL = { content = "INHALT", overhaul = "UMBAU", total_conversion = "KOMPLETT" }
  local function zeichenzahl(t) return #(t:gsub("[\128-\191]", "")) end
  local function kuerzen(t, n)
    local aus, i = {}, 0
    for z in t:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
      i = i + 1
      if i > n then break end
      aus[i] = z
    end
    return table.concat(aus)
  end
  local function verwaltung_einhaengen()
    local ok, MS = G.port_modul("src.mods.ManagerState")
    if not ok or type(MS) ~= "table" or type(MS.rowsForScreen) ~= "function" then
      error("src.mods.ManagerState nicht ladbar", 0)
    end
    -- erneuter Spielstart lädt die Mods neu, das Port-Modul bleibt: immer von den Port-Funktionen aus einhängen
    local orig = rawget(MS, "__dgm_g2_mv_orig")
    if type(orig) ~= "table" then
      orig = {}
      for _, n in ipairs({ "rowsForScreen", "orderRows", "notify", "drawOverlay", "drawDetail" }) do
        orig[n] = MS[n]
      end
      rawset(MS, "__dgm_g2_mv_orig", orig)
    end
    local Font = require("src.render.Font")
    local function de(t)
      local e = G.literale and G.literale[DATEI_MV]
      if type(t) ~= "string" or not (e and G.tauschen) then return t end
      return G.tauschen(t, e)
    end
    -- Kategorien schreiben die Manifeste verschieden („Translation“, „GRAPHICS“): auch in Großbuchstaben nachschlagen
    local function kategorie(t)
      if type(t) ~= "string" then return t end
      local w = de(t)
      if w == t and de(t:upper()) ~= t:upper() then w = de(t:upper()) end
      return w
    end
    local alt_rows = orig.rowsForScreen
    MS.rowsForScreen = function(self, ...)
      local rows = alt_rows(self, ...)
      if type(rows) ~= "table" then return rows end
      for _, r in ipairs(rows) do
        if type(r) == "table" and type(r.label) == "string" and not r.mod and not r.profile then
          if r.header and self.screen == "list" and self.tab == 1 then
            r.label = kategorie(r.label)
          else
            r.label = de(r.label)
          end
        end
      end
      return rows
    end
    -- Ladereihenfolge („< LOAD #2/4 >“, „LOAD #1 OF 1“): Zahlen aus der Zeile, Text deutsch
    if type(orig.orderRows) == "function" then
      local alt_order = orig.orderRows
      MS.orderRows = function(self, m, ...)
        local rows = alt_order(self, m, ...)
        for _, r in ipairs(type(rows) == "table" and rows or {}) do
          local a, n
          if type(r.label) == "string" then a, n = r.label:match("(%d+)%D+(%d+)") end
          if a then r.label = r.adjust and ("PLATZ %s/%s"):format(a, n) or ("PLATZ %s VON %s"):format(a, n) end
        end
        return rows
      end
    end
    if type(orig.notify) == "function" then
      local alt_notify = orig.notify
      MS.notify = function(self, text, ...) return alt_notify(self, de(text), ...) end
    end
    if type(orig.drawOverlay) == "function" then
      local alt_overlay = orig.drawOverlay
      MS.drawOverlay = function(self, ...)
        local o = self.overlay
        if type(o) ~= "table" or type(o.lines) ~= "table" then return alt_overlay(self, ...) end
        local alt_lines, neu = o.lines, {}
        for i, z in ipairs(alt_lines) do neu[i] = de(z) end
        o.lines = neu
        danach(function() o.lines = alt_lines end, alt_overlay, self, ...)
      end
    end
    if type(orig.drawDetail) == "function" then
      local alt_detail = orig.drawDetail
      MS.drawDetail = function(self, ...)
        local m = self.currentMod
        if type(m) ~= "table" then return alt_detail(self, ...) end
        local status = m.enabled and "AN" or "AUS"
        local okr, hier = pcall(self.runsHere, self, m)
        if m.state == "wrong_generation" or (okr and not hier) then
          status = status .. " (NICHT HIER)"
        elseif m.state == "blocked_dependency" then
          status = status .. " ?"
        elseif m.error then
          status = status .. " !"
        end
        local oks, vorgemerkt = pcall(self.isStaged, self, m)
        if oks and vorgemerkt then status = status .. " (VORGEMERKT)" end
        local kat, prof = kategorie(m.category or "OTHER"), PROFIL[m.profile or "content"] or tostring(m.profile)
        local zeile = kat .. " / " .. prof
        if zeichenzahl(zeile) > 17 then zeile = kat .. "/" .. prof end
        if zeichenzahl(zeile) > 17 then zeile = kat end
        local fd = Font.draw
        Font.draw = function(text, x, y, ...)
          if x == 16 and y == 24 then text = kuerzen(status, 17)
          elseif x == 16 and y == 32 then text = kuerzen(zeile, 17) end
          return fd(text, x, y, ...)
        end
        danach(function() Font.draw = fd end, alt_detail, self, ...)
      end
    end
  end

  -- ================================================================ Haken setzen
  -- Die Haken in der Reihenfolge, in der sie gesetzt werden (sie zählt, wo zwei Haken dieselbe Funktion umhüllen,
  -- z. B. MailCompose.drawPanel: Tastaturen, dann Brief).  Zwei Listen, weil Lua je Funktion höchstens 60
  -- Upvalues erlaubt.
  local function haken_teil1(haken, daten, rezept)
    haken("Verkaufen", verkauf_einhaengen)
    -- Wegwerfen: „{NUM} x {STRBUF} weggeworfen.“ – die Menge kommt aus der Rückfrage davor (Rezept mg)
    haken("Wegwerfen", G.mengen_einhaengen, rezept.mg)
    haken("TM-Tasche", tasche_einhaengen, daten.vm)
    haken("PC-Rückfrage", pc_frage_einhaengen)
    haken("PC einschalten", pc_einschalten_einhaengen)
    haken("Frage bleibt", frage_bleibt_einhaengen)
    haken("Uhr", uhr_einhaengen, daten.uhr)
    haken("Sichern", sichern_einhaengen)
    haken("Uhr-Texte", uhrtext_einhaengen)
    haken("Wochentagswahl", wochentag_einhaengen, daten.wochentag)
    haken("Sommerzeit", sommerzeit_einhaengen, daten.ampm)
    haken("Uhr-Pfeile", uhrpfeile_einhaengen, daten.uhrpfeile)
    haken("Käferwettbewerb", wettbewerb_einhaengen)
    haken("Geschlechtswahl", geschlecht_einhaengen, daten.geschlecht)
    haken("Münzfenster", muenzen_einhaengen, daten.muenzen)
    haken("Diplom", diplom_einhaengen, daten.diplom)
    haken("Käfertausch", kaefertausch_einhaengen, daten.kaefertausch)
    haken("Tastaturen", tasten_einhaengen, daten.tasten)
    haken("PC-Menüs", pcmenue_einhaengen, daten.pcmenue)
    haken("Laden-Cursor", laden_cursor_einhaengen)
    haken("Laden-Geld", laden_geld_einhaengen)
    haken("Pokédex-Suche", dexsuche_einhaengen, daten.dexsuche, daten.suchbild)
    haken("Team-Cursor", team_cursor_einhaengen)
    haken("Kampf-KP", kampf_kp_einhaengen)
    haken("Stachler", stachler_einhaengen, daten.rom_text and daten.rom_text.SpikesText)
    haken("Niederlage", niederlage_einhaengen, daten.rom_text and daten.rom_text._WhitedOutText)
    haken("Ortsnamen", ortsnamen_einhaengen, daten.landmarks)
    haken("Hohes Gras", gras_einhaengen)
    haken("Radio", radio_einhaengen)
    haken("Telefon", telefon_einhaengen)
  end

  local function haken_teil2(haken, daten, rezept, edition)
    haken("Ruhmeshalle", ruhmeshalle_einhaengen, daten.hof_trenner)
    haken("Ruhmeshalle Speichern", hof_speichern_einhaengen, daten.rom_text and daten.rom_text._SavingRecordText)
    haken("Artnamen", artname_einhaengen)
    haken("Skriptmenüs", skriptmenue_einhaengen, daten.turmmenue)
    haken("Duellturm-Meldungen", duellturm_einhaengen)
    haken("Statusseite", statusseite_einhaengen, daten.statusseite)
    haken("Team-Untermenü", teammenue_einhaengen, daten.teammenue)
    haken("Statusbild", statusbild_einhaengen, rezept.status_spiegeln)
    haken("Geben/Nehmen", geben_einhaengen)
    haken("Brief", brief_einhaengen, daten.briefsymbol)
    haken("Spielautomat", einsatz_einhaengen, daten.einsatz)
    haken("Startmenü", startmenue_einhaengen)
    haken("Startmenü-Cursor", startmenue_cursor_einhaengen)
    haken("Mod-Verwaltung", verwaltung_einhaengen)
    haken("Pokédex-Optionen", dexoption_einhaengen, rezept.dexoption_oben)
    haken("Pokédex-Liste", dexliste_einhaengen)
    haken("Kampfmenü", kampfmenue_einhaengen, daten.kampfmenue)
    haken("Attackenliste", attacken_striche_einhaengen)
    haken("Kampf-Level", kampf_level_einhaengen)
    haken("Frontbild", frontbild_einhaengen)
    haken("Gegner schickt", gegner_schickt_einhaengen)
    haken("Ballwurf-Text", ballwurf_text_einhaengen)
    haken("Fang-Vorführung", fangvorfuehrung_einhaengen)
    haken("Los!", los_einhaengen)
    haken("EP-Level", ep_level_einhaengen)
    haken("Namensvorschläge", namen_einhaengen, daten.namen2, edition)
    haken("Namenssymbol", namensymbol_einhaengen)
    haken("Surf-Farbe", surffarbe_einhaengen, edition)
    haken("Wasserpalette", wasserpalette_einhaengen)
    haken("Turmsäulen", turmsaeulen_einhaengen)
    haken("Figuren am Kasten", figuren_am_kasten_einhaengen)
    haken("Schritttempo", schritttempo_einhaengen)
    haken("Skripttakt", skripttakt_einhaengen, edition)
    haken("Kasten bleibt", kasten_bleibt_einhaengen)
    haken("Figurenfolge", figurenfolge_einhaengen)
    haken("Folgen", folgen_einhaengen)
    haken("Pension", pension_einhaengen, edition)
    haken("Trainer-DVs", trainer_dvs_einhaengen, daten.trainer_dvs)
    haken("Teamliste Geschlecht", teamgeschlecht_einhaengen, daten.teamgeschlecht)
    haken("Pokédex-Modi", dexmodi_einhaengen, daten.dexmodi)
    haken("Spielstand-Fenster", spielstand_einhaengen, rezept.spielstand)
    haken("POKéDEX-Zeile", pokedex_zeile_einhaengen)
    haken("Box-Menü", boxmenue_einhaengen, rezept.boxmenue)
    haken("JA/NEIN", ja_nein_einhaengen, rezept.ja_nein)
    haken("Beutel-Untermenü", beutel_einhaengen, rezept.beutel_spalte)
    haken("NPC-Namen", npcnamen_einhaengen, daten.npcnamen, rezept.npcnamen)
  end

  -- ================================================================ Start
  function K.start()
    local edition = GameVersion.get()
    local id = IMPORT[edition]
    if not id then return end
    local info, err = mod.imports:info(id)
    if not info then
      mod.log:warn("Definitiv German: deutsche ROM für %s nicht importiert (%s) – das Spiel bleibt englisch. "
        .. "Im Launcher unter MODS die deutsche ROM importieren.", edition, tostring(err))
      return
    end
    local Z = assert(G.datei("zeichen.lua"))
    local rezept, rerr = G.datei("rezept_" .. edition .. ".lua")
    if not rezept then
      mod.log:warn("Definitiv German: Rezept fehlt: %s", tostring(rerr))
      return
    end
    local rezept_text = mod:read("rezept_" .. edition .. ".lua") or ""
    -- Cache gilt nur für genau diesen Mod-Stand: Rezept, Kern, gemeinsame Bausteine und Zeichensatz (zeichen.lua
    -- bestimmt Lesen und Schreiben der Texte) über ihre Prüfsumme
    local stand = G.pruefsumme(rezept_text .. (mod:read("kern.lua") or "") .. (mod:read("gemeinsam.lua") or "")
      .. (mod:read("zeichen.lua") or ""))
    local schluessel = ("v1/%s/%s/%s-%s/%s-%s"):format(edition, info.md5 or "?", MODVERSION, stand:sub(2),
      Version.engine or "?", Version.cache or "?")
    local bericht = {}
    local daten, bilder = G.cache_lesen(schluessel)
    if daten then
      bericht.quelle = "Cache"
    else
      local rom, rerr2 = mod.imports:read(id, 0, info.size)
      if not rom then
        mod.log:warn("Definitiv German: deutsche ROM nicht lesbar: %s", tostring(rerr2))
        return
      end
      local t0 = love.timer and love.timer.getTime() or 0
      local fehler
      daten, bilder, fehler = extrahieren(edition, rom, rezept, Z)
      for _, f in ipairs(fehler) do mod.log:warn("Definitiv German: %s", f) end
      bericht.quelle = ("DE-ROM (%.1f s)"):format((love.timer and love.timer.getTime() or 0) - t0)
      if #fehler == 0 then G.cache_schreiben(schluessel, daten, bilder) end
    end
    registries(daten, bericht)
    puffer_einhaengen(rezept.pf, { _MartBoughtText = function() return verkauf_menge end })
    -- Einhängen mit Meldung: schlägt ein Haken fehl (Port-Stand geändert), steht das im Log statt still zu fehlen.
    local function haken(name, f, ...)
      local ok, err2 = pcall(f, ...)
      if not ok then mod.log:warn("Definitiv German: %s: %s", name, tostring(err2)) end
    end
    haken_teil1(haken, daten, rezept)
    haken_teil2(haken, daten, rezept, edition)
    bericht.porttexte = G.porttexte_einhaengen(daten.porttexte, daten.portkontexte, daten.rom_text)
    G.romliterale_einhaengen(daten.romliterale)
    haken("Taschennamen", taschennamen_einhaengen)
    haken("Trainerpass", trainerpass_einhaengen, rezept.trainerpass)
    haken("Statuskürzel", statuskuerzel_einhaengen)
    mod.events:on("mods.loaded", function(ev)
      -- Tabellen setzen Port-Module zusammen, die ihrerseits Link-Module nachladen (src.link.Handshake); der Loader
      -- schriebe das dem Mod zu („undeclared network require“) – wie G.port_modul ohne Mod-Zuschreibung laufen lassen
      local ok_rt, Runtime = pcall(require, "src.mods.Runtime")
      local vorher, vorher_r = ok_rt and Runtime.currentMod, ok_rt and Runtime.modRequire
      if ok_rt then Runtime.currentMod, Runtime.modRequire = nil, nil end
      local ok, f = pcall(tabellen, ev and ev.data or {}, daten, bilder, bericht, schluessel)
      if ok_rt then Runtime.currentMod, Runtime.modRequire = vorher, vorher_r end
      if not ok then mod.log:warn("Definitiv German: %s", tostring(f)) end
      mod.log:info("Definitiv German Gen 2 (%s): %d Felder, %d Bilder", edition, bericht.felder or 0,
        bericht.bilder or 0)
    end)
    mod.events:on("game.ready", function(ev)
      if ev and ev.game then pcall(spielobjekt, ev.game, daten) end
    end)
    mod.log:info("Definitiv German Gen 2 (%s): %d Skripttexte, %d Texte, %d Pokémon, %d Port-Texte – aus %s",
      edition, bericht.skripttexte or 0, bericht.texte or 0, bericht.pokemon or 0, bericht.porttexte or 0,
      bericht.quelle)
    K.aktiv = true
    return true
  end

  return K
end
