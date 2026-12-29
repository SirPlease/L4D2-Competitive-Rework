#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>
#include <colors>

#define FIX_BOT_NAME			"k9Q6CK42"
#define SPEC_MESSAGE_COOLDOWN	7.0

enum L4D2Team
{
	L4D2Team_None = 0,
	L4D2Team_Spectator,
	L4D2Team_Survivor,
	L4D2Team_Infected,
	L4D2Team_L4D1_Survivor,

	L4D2Team_Size
}

static const L4D2Team g_eOppositeTeam[view_as<int>(L4D2Team_Size)] =
{
	L4D2Team_None,
	L4D2Team_Spectator,
	L4D2Team_Infected,
	L4D2Team_Survivor,
	L4D2Team_L4D1_Survivor
};

ConVar
	g_hCvarAllowSpectate,
	g_hCvarBlockInTank,
	g_hCvarSupressSpectate,
	g_hCvarSurvivorLimit,
	g_hCvarMaxPlayerZombies;

L4D2Team g_ePendingSwaps[MAXPLAYERS + 1];

bool
	g_bRespectating[MAXPLAYERS + 1],
	g_bMapActive;

float g_fSpecMessageCooldownEnd[MAXPLAYERS + 1];

public Plugin myinfo =
{
	name		= "Player Management Plugin",
	author		= "CanadaRox, Sir",
	description = "Add commands for swapping player teams and spectating.",
	version		= "7.2",
	url			= "https://github.com/SirPlease/L4D2-Competitive-Rework"
};

public void OnPluginStart()
{
	LoadTranslation("common.phrases");
	LoadTranslation("playermanagement.phrases");

	RegAdminCmd("sm_swap", Cmd_Swap, ADMFLAG_KICK, "sm_swap <player1> [player2] ... [playerN] - swap all listed players to opposite teams");
	RegAdminCmd("sm_swapto", Cmd_SwapTo, ADMFLAG_KICK, "sm_swapto [force] <teamnum> <player1> [player2] ... [playerN] - swap all listed players to <teamnum> (1,2, or 3)");
	RegAdminCmd("sm_swapteams", Cmd_SwapTeams, ADMFLAG_KICK, "sm_swapteams - swap the players between both teams");
	RegAdminCmd("sm_fixbots", Cmd_FixBots, ADMFLAG_BAN, "sm_fixbots - Spawns survivor bots to match survivor_limit");
	RegConsoleCmd("sm_spectate", Cmd_Spectate, "Moves you to the spectator team");
	RegConsoleCmd("sm_spec", Cmd_Spectate, "Moves you to the spectator team");
	RegConsoleCmd("sm_s", Cmd_Spectate, "Moves you to the spectator team");

	g_hCvarAllowSpectate = CreateConVar("sm_allow_spectate_command", "1", "Allow players to use !spectate/!spec/!s");
	g_hCvarBlockInTank = CreateConVar("sm_blockspecintank", "0", "Block survivors from spectating while a Tank is in play", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_hCvarSupressSpectate = CreateConVar("l4d_pm_supress_spectate", "0", "Don't print messages when players spectate");

	g_hCvarSurvivorLimit = FindConVar("survivor_limit");
	g_hCvarSurvivorLimit.AddChangeHook(ConVarChanged_SurvivorLimit);
	g_hCvarMaxPlayerZombies = FindConVar("z_max_player_zombies");

	AddCommandListener(Listener_JoinTeam, "jointeam");
	HookEvent("player_disconnect", Event_PlayerDisconnect);
}

public void OnPluginEnd()
{
	// Kick any still waiting fixbots when the plugin unloads
	char sName[MAX_NAME_LENGTH];
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientConnected(i) && IsFakeClient(i) && GetClientName(i, sName, sizeof(sName)) && StrContains(sName, FIX_BOT_NAME) != -1)
			KickClient(i);
	}
}

public void OnClientPutInServer(int client)
{
	g_bRespectating[client] = false;
	g_fSpecMessageCooldownEnd[client] = 0.0;
}

public void OnMapStart()
{
	g_bMapActive = true;
	HookEntityOutput("info_director", "OnGameplayStart", Output_OnGameplayStart);
}

public void OnMapEnd()
{
	g_bMapActive = false;
}

public Action L4D_OnEnterGhostStatePre(int client)
{
	return g_bRespectating[client] ? Plugin_Handled : Plugin_Continue;
}

public Action OnClientCommand(int client, int args)
{
	return g_bRespectating[client] ? Plugin_Handled : Plugin_Continue;
}

public Action OnClientSayCommand(int client, const char[] command, const char[] sArgs)
{
	return g_bRespectating[client] ? Plugin_Stop : Plugin_Continue;
}

void Output_OnGameplayStart(const char[] output, int caller, int activator, float delay)
{
	if (GetHumanCount())
		FixBotCount();
}

void ConVarChanged_SurvivorLimit(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (g_bMapActive && GetHumanCount())
		FixBotCount();
}

Action Cmd_FixBots(int client, int args)
{
	if (client && !IsClientInGame(client))
		return Plugin_Handled;

	if (client)
		CPrintToChatAll("%t %t", "Tag", "FixBot", client);
	else
		CPrintToChatAll("%t %t", "Tag", "FixBotConsole");

	FixBotCount();
	return Plugin_Handled;
}

Action Cmd_Spectate(int client, int args)
{
	if (!g_hCvarAllowSpectate.BoolValue)
		return Plugin_Handled;

	if (!client || !IsClientInGame(client))
		return Plugin_Handled;

	L4D2Team team = GetClientTeamEx(client);
	if (team == L4D2Team_Survivor)
	{
		if (g_hCvarBlockInTank.BoolValue && L4D2_IsTankInPlay())
		{
			CPrintToChat(client, "%t %t", "Tag", "NoSnoop");
			return Plugin_Handled;
		}

		if ((L4D2_GetInfectedAttacker(client) != -1 && !L4D_IsPlayerIncapacitated(client)) || L4D2_GetQueuedPummelAttacker(client) != -1)
		{
			CPrintToChat(client, "%t %t", "Tag", "WhileCapped");
			return Plugin_Handled;
		}

		ChangeClientTeamEx(client, L4D2Team_Spectator, true);
	}
	else if (team == L4D2Team_Infected)
	{
		if (L4D2_GetPlayerZombieClass(client) == L4D2ZombieClass_Tank)
			return Plugin_Handled;

		if (!L4D_IsPlayerGhost(client) && !IsChargerInCharge(client))
			ForcePlayerSuicide(client);

		ChangeClientTeamEx(client, L4D2Team_Spectator, true);
	}
	else
	{
		/*
			Swap spectator to infected and then back to spectator.
			We'll block their commands until the next frame to prevent abuse.
		*/
		g_bRespectating[client] = true;
		ChangeClientTeamEx(client, L4D2Team_Infected, true);
		RequestFrame(Frame_Respectate, GetClientUserId(client));
	}

	float fNow = GetEngineTime();
	if (fNow >= g_fSpecMessageCooldownEnd[client])
	{
		if (!g_hCvarSupressSpectate.BoolValue && team != L4D2Team_Spectator)
			CPrintToChatAllEx(client, "%t %t", "Tag", "BecomeSpectator", client);

		g_fSpecMessageCooldownEnd[client] = fNow + SPEC_MESSAGE_COOLDOWN;
	}

	return Plugin_Handled;
}

void Frame_Respectate(int userid)
{
	int client = GetClientOfUserId(userid);
	if (client && IsClientInGame(client))
	{
		ChangeClientTeamEx(client, L4D2Team_Spectator, true);
		g_bRespectating[client] = false;
	}
}

Action Listener_JoinTeam(int client, const char[] command, int argc)
{
	if (!client || !IsClientInGame(client) || argc < 1)
		return Plugin_Handled;

	// Block a jockey from switching team while they have a victim, because the game doesn't handle it properly x)
	if (GetClientTeamEx(client) == L4D2Team_Infected
		&& L4D2_GetPlayerZombieClass(client) == L4D2ZombieClass_Jockey
		&& GetEntProp(client, Prop_Send, "m_jockeyVictim") > 0)
		return Plugin_Handled;

	return Plugin_Continue;
}

/*
	Player controlled boomers will become AI and take damage from the leaving player, causing them to explode and bile survivors.
	Basically all we do here is make the boomer commit seppuku before they fully disconnect (self-damage won't bile survivors).
*/
void Event_PlayerDisconnect(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (!client || !IsClientInGame(client) || IsFakeClient(client) || GetClientTeamEx(client) != L4D2Team_Infected)
		return;

	if (IsPlayerAlive(client) && !L4D_IsPlayerGhost(client) && L4D2_GetPlayerZombieClass(client) == L4D2ZombieClass_Boomer)
		ForcePlayerSuicide(client);
}

Action Cmd_SwapTeams(int client, int args)
{
	if (client && !IsClientInGame(client))
		return Plugin_Handled;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && !IsFakeClient(i) && IsPlayer(i))
			g_ePendingSwaps[i] = g_eOppositeTeam[GetClientTeam(i)];
	}

	ApplySwaps(client, false);
	return Plugin_Handled;
}

Action Cmd_Swap(int client, int args)
{
	if (client && !IsClientInGame(client))
		return Plugin_Handled;

	if (args < 1)
	{
		CReplyToCommand(client, "%t %t: sm_swap <player1> <player2> ... <playerN>", "Tag", "Usage");
		return Plugin_Handled;
	}

	int[] iTargets = new int[MaxClients + 1];
	for (int i = 1; i <= args; i++)
	{
		int iTargetCount = GetArgTargets(i, iTargets, MaxClients + 1);
		for (int j = 0; j < iTargetCount; j++)
		{
			if (IsClientInGame(iTargets[j]))
				g_ePendingSwaps[iTargets[j]] = g_eOppositeTeam[GetClientTeamEx(iTargets[j])];
		}
	}

	ApplySwaps(client, false);
	return Plugin_Handled;
}

Action Cmd_SwapTo(int client, int args)
{
	if (client && !IsClientInGame(client))
		return Plugin_Handled;

	if (args < 2)
	{
		CReplyToCommand(client, "%t %t: sm_swapto <teamnum> <player1> <player2> ... <playerN>\n%d = Spectators, %d = Survivors, %d = Infected", "Tag", "Usage", L4D2Team_Spectator, L4D2Team_Survivor, L4D2Team_Infected);
		CReplyToCommand(client, "%t %t: sm_swapto force <teamnum> <player1> <player2> ... <playerN>\n%d = Spectators, %d = Survivors, %d = Infected", "Tag", "Usage", L4D2Team_Spectator, L4D2Team_Survivor, L4D2Team_Infected);
		return Plugin_Handled;
	}

	char sArg[MAX_NAME_LENGTH];
	GetCmdArg(1, sArg, sizeof(sArg));

	bool bForce = StrEqual(sArg, "force");
	if (bForce)
		GetCmdArg(2, sArg, sizeof(sArg));

	L4D2Team team = view_as<L4D2Team>(StringToInt(sArg));
	if (team < L4D2Team_Spectator || team > L4D2Team_Infected)
	{
		CReplyToCommand(client, "%t %t", "Tag", "ValidTeams", L4D2Team_Spectator, L4D2Team_Survivor, L4D2Team_Infected);
		return Plugin_Handled;
	}

	int[] iTargets = new int[MaxClients + 1];
	for (int i = bForce ? 3 : 2; i <= args; i++)
	{
		int iTargetCount = GetArgTargets(i, iTargets, MaxClients + 1);
		for (int j = 0; j < iTargetCount; j++)
		{
			if (IsClientInGame(iTargets[j]))
				g_ePendingSwaps[iTargets[j]] = team;
		}
	}

	ApplySwaps(client, bForce);
	return Plugin_Handled;
}

void Frame_KickBot(int userid)
{
	int client = GetClientOfUserId(userid);
	if (client)
		KickClient(client);
}

int GetArgTargets(int arg, int[] targets, int maxTargets)
{
	char sArg[MAX_NAME_LENGTH], sTargetName[MAX_TARGET_LENGTH];
	bool bTnIsMl;

	GetCmdArg(arg, sArg, sizeof(sArg));
	return ProcessTargetString(sArg, 0, targets, maxTargets, COMMAND_FILTER_NO_BOTS, sTargetName, sizeof(sTargetName), bTnIsMl);
}

void ApplySwaps(int sender, bool force)
{
	// Move everyone to spectators first, so the team slot counts are right for the second pass.
	for (int client = 1; client <= MaxClients; client++)
	{
		if (!IsClientInGame(client))
			continue;

		L4D2Team team = GetClientTeamEx(client);
		if (team == g_ePendingSwaps[client] || g_ePendingSwaps[client] == L4D2Team_None)
			continue;

		if (team == L4D2Team_Infected && L4D2_GetPlayerZombieClass(client) != L4D2ZombieClass_Tank && !IsChargerInCharge(client))
			ForcePlayerSuicide(client);

		ChangeClientTeamEx(client, L4D2Team_Spectator, true);
	}

	for (int client = 1; client <= MaxClients; client++)
	{
		if (!IsClientInGame(client) || g_ePendingSwaps[client] == L4D2Team_None)
			continue;

		if (!ChangeClientTeamEx(client, g_ePendingSwaps[client], force) && sender > 0)
			CPrintToChat(sender, "%t %t", "Tag", "CouldNotSwitched", client);

		g_ePendingSwaps[client] = L4D2Team_None;
	}
}

bool ChangeClientTeamEx(int client, L4D2Team team, bool force)
{
	if (GetClientTeamEx(client) == team)
		return true;

	if (!force && GetTeamHumanCount(team) == GetTeamMaxHumans(team))
		return false;

	if (team != L4D2Team_Survivor)
	{
		ChangeClientTeam(client, view_as<int>(team));
		return true;
	}

	int bot = FindSurvivorBot();
	if (bot == -1)
		return false;

	L4D_SetHumanSpec(bot, client);
	L4D_TakeOverBot(client);
	return true;
}

int GetTeamHumanCount(L4D2Team team)
{
	int iHumans;
	for (int client = 1; client <= MaxClients; client++)
	{
		if (IsClientInGame(client) && !IsFakeClient(client) && GetClientTeamEx(client) == team)
			iHumans++;
	}

	return iHumans;
}

int GetHumanCount()
{
	int iHumans;
	for (int client = 1; client <= MaxClients; client++)
	{
		if (IsClientConnected(client) && !IsFakeClient(client))
			iHumans++;
	}

	return iHumans;
}

int GetTeamMaxHumans(L4D2Team team)
{
	if (team == L4D2Team_Survivor)
		return g_hCvarSurvivorLimit.IntValue;

	if (team == L4D2Team_Infected)
		return g_hCvarMaxPlayerZombies.IntValue;

	return MaxClients;
}

int FindSurvivorBot()
{
	for (int client = 1; client <= MaxClients; client++)
	{
		if (IsClientInGame(client) && IsFakeClient(client) && GetClientTeamEx(client) == L4D2Team_Survivor)
			return client;
	}

	return -1;
}

bool IsPlayer(int client)
{
	L4D2Team team = GetClientTeamEx(client);
	return team == L4D2Team_Survivor || team == L4D2Team_Infected;
}

bool IsChargerInCharge(int client)
{
	if (!IsPlayerAlive(client) || L4D2_GetPlayerZombieClass(client) != L4D2ZombieClass_Charger)
		return false;

	int ability = GetEntPropEnt(client, Prop_Send, "m_customAbility");
	if (ability != -1 && GetEntProp(ability, Prop_Send, "m_isCharging"))
		return true;

	return GetEntPropEnt(client, Prop_Send, "m_carryVictim") != -1 || !!(GetEntityFlags(client) & FL_FROZEN);
}

void FixBotCount()
{
	int iSurvivorCount;
	for (int client = 1; client <= MaxClients; client++)
	{
		if (IsClientInGame(client) && GetClientTeamEx(client) == L4D2Team_Survivor)
			iSurvivorCount++;
	}

	int iLimit = g_hCvarSurvivorLimit.IntValue;
	for (; iSurvivorCount < iLimit; iSurvivorCount++)
	{
		int bot = CreateFakeClient(FIX_BOT_NAME);
		if (bot)
		{
			ChangeClientTeam(bot, view_as<int>(L4D2Team_Survivor));
			RequestFrame(Frame_KickBot, GetClientUserId(bot));
		}
	}

	for (int client = 1; client <= MaxClients && iSurvivorCount > iLimit; client++)
	{
		if (IsClientInGame(client) && IsFakeClient(client) && GetClientTeamEx(client) == L4D2Team_Survivor)
		{
			iSurvivorCount--;
			KickClient(client);
		}
	}
}

L4D2Team GetClientTeamEx(int client)
{
	return view_as<L4D2Team>(GetClientTeam(client));
}

void LoadTranslation(const char[] translation)
{
	char sPath[PLATFORM_MAX_PATH], sName[64];
	FormatEx(sName, sizeof(sName), "translations/%s.txt", translation);
	BuildPath(Path_SM, sPath, sizeof(sPath), sName);
	if (!FileExists(sPath))
		SetFailState("Missing translation file %s.txt", translation);

	LoadTranslations(translation);
}
