# TagDock MCP for ChatGPT on Mac

English · [Deutsch](TagDock-MCP-Setup.de.md)

## Set up in TagDock

1. Unzip the download and move **Tagdock.app** to **Applications**. Quit any older copy of TagDock before replacing it.
2. Open TagDock and select the music folder you want to use.
3. Click the gear icon in the top-right corner to open **Settings**. Under **Connect ChatGPT**, click **Connect…** and confirm the folder. TagDock adds the local MCP server to the ChatGPT configuration and backs up any existing configuration file.
4. Quit ChatGPT with **⌘Q**, reopen it, and type `/mcp` in a session running locally on your Mac to check the connection.

## Set up manually

1. Open **Settings → MCP servers → Add server** in the ChatGPT Mac app.
2. Enter these values:

   | Setting | Value |
   | --- | --- |
   | Name | `tagdock` |
   | Transport | `STDIO` |
   | Command | `/usr/bin/perl` |
   | First argument | `/Applications/Tagdock.app/Contents/Resources/tagdock-mcp.pl` |
   | Second argument | Absolute path to your music folder, such as `/Users/yourname/Music/Music` |

3. Save the server and select **Restart**. Use a session running locally on your Mac and type `/mcp` to see the connected servers.

## Test the connection

Try asking “Find five MP3s without a genre using TagDock.”

To test an edit, ask “Show me a preview of clearing the comment on MP3s whose comment is exactly TraxCrate.com.” Confirm the preview in the chat if the selection is correct.

The server searches the configured folder and its subfolders. Each preview covers one tag field and up to 100 files. Before applying an edit, the server verifies a copy of the original in a folder whose name begins with `.tagdock-mcp-backup-` inside your music folder. TagDock reports the exact path after saving. Press **⌘⇧G** in Finder to open that path. If TagDock is already open, reload the folder after making edits.

## Set up using the configuration file

Add the following entry to `~/.codex/config.toml`. Change the second argument to your music folder. If you installed TagDock elsewhere, update the app path as well.

```toml
[mcp_servers.tagdock]
command = "/usr/bin/perl"
args = ["/Applications/Tagdock.app/Contents/Resources/tagdock-mcp.pl", "/Users/yourname/Music/Music"]
tool_timeout_sec = 180
default_tools_approval_mode = "writes"
```

The `writes` setting asks for approval when the write tool is called. The MCP server runs as a local process. Tags retrieved through MCP can appear as tool results in your ChatGPT session.

[Official MCP setup instructions](https://learn.chatgpt.com/docs/extend/mcp)
