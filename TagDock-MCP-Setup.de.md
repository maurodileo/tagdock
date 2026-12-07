# TagDock-MCP für ChatGPT auf dem Mac

[English](TagDock-MCP-Setup.md) · Deutsch

## Einrichtung in TagDock

1. Entpacke das ZIP und verschiebe **Tagdock.app** nach **Programme**. Beende eine laufende ältere TagDock-Version, bevor du sie ersetzt.
2. Starte TagDock und öffne den Musikordner, den du verwenden möchtest.
3. Öffne oben rechts das Zahnrad für **Einstellungen**, wähle bei **ChatGPT verbinden** die Schaltfläche **Verbinden …** und bestätige den Ordner. TagDock ergänzt die lokale ChatGPT-Konfiguration und sichert eine vorhandene Konfigurationsdatei.
4. Beende ChatGPT mit **⌘Q**, öffne es erneut und prüfe in einer Sitzung mit lokalem Mac den Eintrag mit `/mcp`.

## Manuelle Einrichtung

1. Öffne in der **ChatGPT-Mac-App → Einstellungen → MCP servers → Add server**.
2. Verwende diese Werte:

   | Einstellung | Wert |
   | --- | --- |
   | Name | `tagdock` |
   | Transport | `STDIO` |
   | Command | `/usr/bin/perl` |
   | Erstes Argument | `/Applications/Tagdock.app/Contents/Resources/tagdock-mcp.pl` |
   | Zweites Argument | Absoluter Pfad zu deinem Musikordner. Beispiel `/Users/deinname/Music/Musik` |

3. Speichere den Server und wähle **Restart**. Mit `/mcp` im Chat siehst du die verbundenen Server. Verwende eine Sitzung mit lokalem Mac als Ausführungsumgebung.

## Verbindung testen

Sag zum Beispiel «Suche mit TagDock fünf MP3s ohne Genre.»

Für einen Schreibtest sag «Zeig mir eine Vorschau für die MP3s, deren Kommentar exakt TraxCrate.com lautet. Ich will den Kommentar bei diesen Dateien leeren.» Bestätige die Vorschau im Chat, wenn die Auswahl stimmt.

Der Server durchsucht den eingetragenen Ordner inklusive Unterordnern. Jede Vorschau betrifft ein Tag-Feld und bis zu 100 Dateien. Beim Anwenden legt der Server vor jeder Änderung eine geprüfte Kopie in einem Ordner mit dem Präfix `.tagdock-mcp-backup-` unter deinem Musikordner ab. Den genauen Pfad meldet er nach dem Schreiben. Mit **⌘⇧G** kannst du den Pfad im Finder öffnen. Wenn TagDock schon geöffnet ist, lade den Ordner nach Änderungen erneut.

## Alternative Einrichtung über die Konfigurationsdatei

Der folgende Eintrag gehört in `~/.codex/config.toml`. Passe das zweite Argument an deinen Musikordner an. Falls du die App woanders ablegst, passe auch den App-Pfad an.

```toml
[mcp_servers.tagdock]
command = "/usr/bin/perl"
args = ["/Applications/Tagdock.app/Contents/Resources/tagdock-mcp.pl", "/Users/deinname/Music/Musik"]
tool_timeout_sec = 180
default_tools_approval_mode = "writes"
```

Die Einstellung `writes` fordert eine Bestätigung beim Aufruf des Schreibwerkzeugs an. Der MCP-Server läuft als lokaler Prozess. Die Tags, die du über MCP abrufst, können als Werkzeugergebnisse in der ChatGPT-Sitzung erscheinen.

[Offizielle Anleitung zur Einrichtung von MCP](https://learn.chatgpt.com/docs/extend/mcp)
