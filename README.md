<p align="center"><img src="banner.png" alt="Definitiv German Gen 2" width="100%"></p>

# Definitiv German Gen 2

Komplett deutsche Goldene, Silberne und Kristall-Edition für [gen1recomp](https://github.com/bryanthaboi/gen1recomp) – so, als wäre
die englische ROM die deutsche.

*A full German translation mod for gen1recomp (Gold, Silver, Crystal). It reads everything from your own German ROMs.*

## Was der Mod macht

- **Texte und Namen** – Dialoge, Kämpfe, Menüs, Pokédex, Pokémon, Attacken, Items, Trainer, Orte – im Wortlaut
  der deutschen Originale
- **Schrift und Tastaturen** – Umlaute, ß und die Sonderzeichen der deutschen Spiele; Namen, Boxen und Briefe
  mit Ä, Ö, Ü, ä, ö, ü und ß, angeordnet wie im Original
- **Grafiken** – Titelbild, Beutel, PokéCom, Trainerpass, Pokédex, Diplom, Intro, Icognito-Szenen, Schilder,
  Kristall: Geheimgabe
- **Anordnung** – Menüs, Kästen und Spalten sitzen wie in der deutschen ROM; Kristall: Anmeldung und
  Level-Auswahl im Duellturm wie im Original
- **Figuren an Kästen** – Figuren unter einem Text- oder Menükasten verschwinden ganz, Figuren direkt daneben
  liegen über dem Rahmen, und am Bildrand angeschnittene Figuren werden ausgeblendet, solange ein Kasten steht
- **Takt** – Textkästen, Drehungen, Blenden und Gefühlsblasen in Skriptszenen so lange wie in der deutschen ROM
- **Zusätze von gen1recomp** – Optionen, Mod-Verwaltung und Link-Meldungen auf Deutsch

Der Mod enthält **keine Texte oder Grafiken der Spiele**, nur Code und „Rezepte“ (Positionen in der ROM). Beim
ersten Start liest er deine deutsche ROM und legt das Ergebnis im Mod-Cache ab; danach startet er aus dem Cache.

## Voraussetzungen

- gen1recomp **0.3.97** oder neuer, mit importierter englischer ROM:
  Gold oder Silber (USA, Europe) bzw. Kristall (USA, Europe) Rev 1 oder (USA) 1.0
- die **deutsche ROM** der Edition, die du spielen willst (jede Edition braucht nur ihre eigene):

| Edition | Datei | MD5 |
|---|---|---|
| Goldene Edition | Pokemon - Goldene Edition (Germany) (SGB Enhanced) (GB Compatible).gbc | `7542ec9b695d4fe38adfdaaa57364d83` |
| Silberne Edition | Pokemon - Silberne Edition (Germany) (SGB Enhanced) (GB Compatible).gbc | `f1f013cd591bc4ea77305bbc9f8cbb3c` |
| Kristall-Edition | Pokemon - Kristall-Edition (Germany).gbc | `a35c0fa2e3b3d1c1779cd9f2352bc427` |

## Installation

1. Im Launcher unter **MODS** den Mod suchen und installieren – oder die `.zip` aus dem
   [neuesten Release](https://github.com/FadeyMods/Definitiv-German-Gen-2/releases/latest) über
   **Import mod .zip** einspielen.
2. In den **Details** des Mods die deutsche ROM auswählen. Der Launcher prüft sie und legt sie beim Mod ab.
3. Mod aktivieren und spielen.

Ist noch der ältere Mod `deutsch-gen2` installiert, bitte entfernen – der Launcher meldet sonst einen Konflikt.

Die Mod-Verwaltung erreichst du im Spiel über **MODS** im START-Menü oder im Launcher unter **MODS**.

## Intro beim Start

Beim Spielstart zeigt der Mod ein kurzes Intro der Edition: Das Modul wird eingesteckt, das Gerät geht an, dann
kommt das Start-Logo. Das Intro endet im ersten Bild des Spiels.

- **Überspringen:** jede Taste, jeder Controller-Knopf, ein Mausklick oder ein Tippen. Der Druck erreicht das Spiel
  nicht.
- **Abschalten:** unter **MODS** beim Mod unter **OPTIONEN..**: `INTRO ZEIGEN` schaltet das Intro ab, `INTRO-TON`
  nur seinen Ton.
- Die Lautstärke folgt der Effekt-Lautstärke des Spiels, die Spielmusik pausiert so lange. Fehlt ein Video oder
  lässt es sich nicht abspielen, startet das Spiel ganz normal.

## Online

Die Online-Funktionen von gen1recomp (KONNEX-Klub online, Arenen, Turniere) sind mit aktivem Mod **nicht
nutzbar**: gen1recomp lässt online nur Mods zu, die nichts am Programm ändern, und dieser Mod muss eingreifen,
um alles aus deiner deutschen ROM zu lesen. Zum Online-Spielen den Mod unter **MODS** abschalten – das Spiel ist
dann englisch.

## Bekannte Abweichungen von der deutschen ROM

Sie kommen von gen1recomp selbst und lassen sich im Mod nicht sauber beheben:

- Der Launcher bleibt englisch.
- Der Abspann ist der von gen1recomp (dessen Mitwirkende statt des Original-Teams); der Mod übersetzt die
  Überschriften.
- Was gen1recomp zusätzlich hat (SPIEL BEENDEN im Hauptmenü; im START-Menü OPTION mit den Optionsseiten von
  gen1recomp, MODS und BEENDEN mit Rückfrage; Mod-Verwaltung, Online-Bereich), gibt es im Original nicht; der Mod
  lässt es wie in gen1recomp und übersetzt es im Stil der deutschen Spiele.
- Ruhmeshalle: die Spielerseite (Name, ID, Spielzeit) steht nur einen Augenblick, Prof. Eichs Bewertung fehlt.
- Texte nach dem Benutzen eines Items im Team-Menü (z. B. Vitamine) zeigt gen1recomp ohne Seitenwechsel auf
  zwei Zeilen.
- Kristall, Duellturm: das kurze Kachelflackern der ROM beim Öffnen der Level-Auswahl fehlt.
- Drucker und Linkkabel: gen1recomp druckt in eine Bilddatei und verbindet über seinen Online-Bereich.

## Danke an

Für das Intro:

- **3D-Grundformen** (Sketchfab, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); verwendet wird nur die
  Form, Farben und Aufdrucke sind eigene): memoov, ddn.design und Wikiti (Game Boy Color), yassineCGI (Game Boy
  Advance), Stoinercraft und Zillious (Game Boy), c4m5ron (Game-Boy-Module), thegraphicsgeek (GBA-Modul)
- **Licht:** Poly Haven (CC0)
- **Geräusche:** einige Aufnahmen von Kenney (www.kenney.nl, CC0). Die Musik und alle übrigen Klänge sind selbst
  komponiert.

Was sich in einer Version geändert hat, steht im jeweiligen
[Release](https://github.com/FadeyMods/Definitiv-German-Gen-2/releases).

Weitere Generationen: [Definitiv German Gen 1](https://github.com/FadeyMods/Definitiv-German-Gen-1) · [Definitiv German Gen 3](https://github.com/FadeyMods/Definitiv-German-Gen-3)
