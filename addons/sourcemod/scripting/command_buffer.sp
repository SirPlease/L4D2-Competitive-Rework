/*
*	[ANY] Command and ConVar - Buffer Overflow Fixer
*	Copyright (C) 2026 Silvers
*
*	This program is free software: you can redistribute it and/or modify
*	it under the terms of the GNU General Public License as published by
*	the Free Software Foundation, either version 3 of the License, or
*	(at your option) any later version.
*
*	This program is distributed in the hope that it will be useful,
*	but WITHOUT ANY WARRANTY; without even the implied warranty of
*	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
*	GNU General Public License for more details.
*
*	You should have received a copy of the GNU General Public License
*	along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/



#define PLUGIN_VERSION 		"2.11.1"

/*======================================================================================
	Plugin Info:

*	Name	:	[ANY] Command and ConVar - Buffer Overflow Fixer
*	Author	:	SilverShot and Peace-Maker
*	Descrp	:	Fixes incorrect ConVars values due to 'Cbuf_AddText: buffer overflow' console error on servers.
*	Link	:	https://forums.alliedmods.net/showthread.php?t=309656
*	Plugins	:	https://sourcemod.net/plugins.php?exact=exact&sortby=title&search=1&author=Silvers

========================================================================================
	Change Log:

2.11.1 (29-Dec-2026)
	- Fixed commands running more than once when a line with multiple commands overflowed the buffer.
	- Fixed endlessly retrying commands that are too long for the engine to accept.
	- Removed the unused pre hook and reduced memory used per stored command.

2.11 (20-Jun-2026)
	- Reverted debugging back to "0". Thanks to "uni963" for reporting.

2.10 (18-Jun-2026)
	- Optimizations. Thanks to "ayrton09_arg" for providing.

2.9b (01-Jul-2025)
	- Updated GameData to support the "Black Mesa" and "Insurgency" games. Thanks to "JustDoItSH" for reporting and requesting.

2.9a (05-Aug-2024)
	- Fixed TF2 signature being broken on Windows due to some game udpate. Thanks to "LapplandBro" for reporting.

2.9 (23-Jan-2024)
	- Fixed memory leak from clearing ArrayList handles. Thanks to "HarryPotter" for help solving.

2.8b (11-Feb-2023)
	- Updated GameData signature for CS:GO. Thanks to "foxsay" for reporting.

2.8 (19-Jan-2022)
	- Fixed leaking handles when triggered to fix buffer issues.

2.7 (06-Dec-2021)
	- Fixed the last version breaking plugin functionality. Thanks to "sorallll" for reporting.

2.6 (27-Nov-2021)
	- Fixed "Failed to grow array" error. Thanks to "azureblue" for reporting.

2.5a (16-Jun-2021)
	- L4D2: Compatibility update for "2.2.1.3" update. Thanks to "ProjectSky" for reporting and "bedildewo" for fixing.
	- GameData .txt file and plugin updated.

2.5 (03-May-2021)
	- Fixed errors when inputting a string with format specifiers. Thanks to "sorallll" for reporting and "Dragokas" for fix.

2.4 (10-May-2020)
	- Added better error log message when gamedata file is missing.
	- Various changes to tidy up code.

2.3 (03-Feb-2020)
	- Fixed debugging using the wrong methodmap. Thanks to "Caaine" for reporting.

2.2 (03-Feb-2020) by Dragokas
	- Added delete to an unused handle.
	- Changed "char" to "static char" in "OnNextFrame" to optimize performance.

2.1 (07-Aug-2018)
	- Added support for GoldenEye and other games using the OrangeBox engine on Windows and Linux.
	- Added support for Left4Dead2 Windows - not required from my testing on a Dedicated Server.
	- Gamedata .txt and plugin updated.

2.0.1 (02-Aug-2018)
	- Turned off debugging.

2.0 (02-Aug-2018)
	- Now fixes all ConVars from being set to incorrect values.
	- Supports CSGO (win/nix), L4D1 (win/nix) and L4D2 (nix).
	- Other games with issues please request support.

1.0 (27-Jun-2018)
	- Initial release.

======================================================================================*/

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <dhooks>

#define GAMEDATA			"command_buffer.games"
#define MAX_COMMAND_LENGTH	511 // Including null terminator. The engine rejects anything longer.

#define DEBUGGING			0

#if DEBUGGING
#define MAX_CVARS			5000
#endif

bool g_NextFrame;
ArrayList g_aCommandList;

public Plugin myinfo =
{
	name = "[ANY] Command and ConVar - Buffer Overflow Fixer",
	author = "SilverShot and Peace-Maker",
	description = "Fixes the 'Cbuf_AddText: buffer overflow' console error on servers, which causes ConVars to use their default value.",
	version = PLUGIN_VERSION,
	url = "https://forums.alliedmods.net/showthread.php?t=309656"
}

public void OnPluginStart()
{
	CreateConVar("command_buffer_version", PLUGIN_VERSION, "Command and ConVar - Buffer Overflow Fixer plugin version.", FCVAR_NOTIFY|FCVAR_DONTRECORD);

	g_aCommandList = new ArrayList(ByteCountToCells(MAX_COMMAND_LENGTH));

	// ====================================================================================================
	// Detour - Anytime convars are added to the buffer this will fire
	// ====================================================================================================
	char sPath[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, sPath, sizeof(sPath), "gamedata/%s.txt", GAMEDATA);
	if( FileExists(sPath) == false ) SetFailState("\n==========\nMissing required file: \"%s\".\nRead installation instructions again.\n==========", sPath);

	Handle hGameData = LoadGameConfigFile(GAMEDATA);
	if( hGameData == null ) SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA);

	Handle hDetour = DHookCreateFromConf(hGameData, "CCommandBuffer::InsertCommand");
	delete hGameData;

	if( !hDetour )
		SetFailState("Failed to find \"CCommandBuffer::InsertCommand\" signature.");

	if( !DHookEnableDetour(hDetour, true, InsertCommandPost) )
		SetFailState("Failed to detour post \"CCommandBuffer::InsertCommand\".");

	delete hDetour;

	// Debug
	#if DEBUGGING
		char cvar[64];
		for( int i = 0; i < MAX_CVARS; i++ )
		{
			FormatEx(cvar, sizeof(cvar), "sm_cvar_test_%d", i);
			CreateConVar(cvar, "0");
		}
		AutoExecConfig(true, "sm_cvar_test");
		RegAdminCmd("sm_cvar_test", sm_cvar_test, ADMFLAG_ROOT);
	#endif
}

#if DEBUGGING
Action sm_cvar_test(int client, int args)
{
	int cv;
	ConVar cvar;
	char temp[64];

	for( int i = 0; i < MAX_CVARS; i++ )
	{
		FormatEx(temp, sizeof(temp), "sm_cvar_test_%d", i);
		cvar = FindConVar(temp);
		if( cvar != null && cvar.IntValue != 1 ) cv++;
	}

	ReplyToCommand(client, "%d out of %d cvars are wrong.", cv, MAX_CVARS);
	return Plugin_Handled;
}
#endif

// ====================================================================================================
// Detour
// ====================================================================================================
MRESReturn InsertCommandPost(Handle hReturn, Handle hParams)
{
	// See if the server was able to insert the command just fine.
	if( DHookGetReturn(hReturn) )
		return MRES_Ignored;

	// Too long rather than an overflow, inserting it again would fail forever.
	int iSize = DHookGetParam(hParams, 2);
	if( iSize >= MAX_COMMAND_LENGTH )
		return MRES_Ignored;

	// The command buffer overflowed. Add the commands again on the next frame.
	if( !g_NextFrame )
	{
		g_NextFrame = true;
		RequestFrame(OnNextFrame);
	}

	// Get command argument. It isn't terminated at the end of the command, any commands after it on the same line follow.
	char sCurrentCommand[MAX_COMMAND_LENGTH];
	DHookGetParamString(hParams, 1, sCurrentCommand, iSize + 1);

	// Debug print
	#if DEBUGGING
		PrintToServer("Fix: [%s]", sCurrentCommand);
	#endif

	g_aCommandList.PushString(sCurrentCommand);

	// Prevent "Cbuf_AddText: buffer overflow" message
	DHookSetReturn(hReturn, true);
	return MRES_Override;
}

// ====================================================================================================
// Reinsert the convars/commands that failed to be executed on the last frame now.
// Doesn't get called when servers hibernating, eg on first start up, until server wakes.
// ====================================================================================================
void OnNextFrame(any na)
{
	// Remove next frame so if they fail it will create the request and execute again on next frame
	g_NextFrame = false;

	// Swap the buffers so we don't add to the list we're currently processing in our InsertServerCommand hook.
	// Executes the ConVars/commands in the order they were.
	ArrayList aCmdList = g_aCommandList;

	// g_aCommandList.Clear(); // Does not free memory, delete and re-create.
	g_aCommandList = new ArrayList(ByteCountToCells(MAX_COMMAND_LENGTH));

	char sCommand[MAX_COMMAND_LENGTH];

	int length = aCmdList.Length;
	for( int i = 0; i < length; i++ )
	{
		// Debug print
		#if DEBUGGING
			static int iCount;
			PrintToServer("Ins: %d %s", iCount++, sCommand);
		#endif

		// Insert
		aCmdList.GetString(i, sCommand, sizeof(sCommand));
		InsertServerCommand("%s", sCommand);

		// Flush the command buffer now. Outside of loop doesn't work - the convars would remain incorrect.
		ServerExecute();
	}

	delete aCmdList;
}