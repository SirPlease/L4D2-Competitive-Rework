#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <left4dhooks>
#include <l4d2lib>
#include <l4d2util_survivors>

/*
	Credits:
	'l4d2_scoremod' by CanadaRox, ProdigySim
	'damage_bonus' by CanadaRox, Stabby
	'l4d2_scoringwip' by ProdigySim
	'srs.scoringsystem' by AtomicStryker
	'scoremod_l4d2center' by sheo (exact payout through the defib penalty)
*/

ConVar
	g_hCvarBonusPerSurvivorMultiplier,
	g_hCvarPermanentHealthProportion,
	g_hCvarPillsHpFactor,
	g_hCvarPillsMaxBonus,
	g_hCvarIncapPenalty,
	g_hCvarSurvivorLimit,
	g_hCvarSurvivalBonus,
	g_hCvarTiebreakBonus,
	g_hCvarDefibPenalty;

float
	g_fMapBonus,
	g_fMapHealthBonus,
	g_fMapDamageBonus,
	g_fMapTempHealth,
	g_fPermHpWorth,
	g_fTempHpWorth;

int
	g_iMapDistance,
	g_iTeamSize,
	g_iPillWorth,
	g_iLostTempHealth[2],
	g_iTempHealth[MAXPLAYERS + 1],
	g_iSurvivorBonus[2],
	g_iTiebreakerDamage[2],		// infected damage per team, in the order they played survivors
	g_iDefibTeam = -1,			// team slot whose defib values we replaced, -1 if none
	g_iSavedDefibsUsed,
	g_iSavedDefibPenalty,
	g_iPendingBonus;

char
	g_sSurvivorState[2][32];

bool
	g_bRoundOver,
	g_bPenaltyBonusSet,
	g_bTiebreakerEligible[2],
	g_bTiebreaker;

public Plugin myinfo =
{
	name = "L4D2 Scoremod+",
	author = "Visor, Sir",
	description = "Survivors that make it score a bonus for their permanent health, the temp health their team didn't lose, and unused pills",
	version = "2.3.0",
	url = "https://github.com/SirPlease/L4D2-Competitive-Rework"
};

public APLRes AskPluginLoad2(Handle plugin, bool late, char[] error, int errMax)
{
	CreateNative("SMPlus_GetHealthBonus", Native_GetHealthBonus);
	CreateNative("SMPlus_GetDamageBonus", Native_GetDamageBonus);
	CreateNative("SMPlus_GetPillsBonus", Native_GetPillsBonus);
	CreateNative("SMPlus_GetTotalBonus", Native_GetTotalBonus);
	CreateNative("SMPlus_GetMaxHealthBonus", Native_GetMaxHealthBonus);
	CreateNative("SMPlus_GetMaxDamageBonus", Native_GetMaxDamageBonus);
	CreateNative("SMPlus_GetMaxPillsBonus", Native_GetMaxPillsBonus);

	RegPluginLibrary("l4d2_hybrid_scoremod");
	return APLRes_Success;
}

public void OnPluginStart()
{
	g_hCvarBonusPerSurvivorMultiplier = CreateConVar("sm2_bonus_per_survivor_multiplier", "0.5", "Total Survivor Bonus = this * Number of Survivors * Map Distance");
	g_hCvarPermanentHealthProportion = CreateConVar("sm2_permament_health_proportion", "0.75", "Permanent Health Bonus = this * Map Bonus; rest goes for Temporary Health Bonus");
	g_hCvarPillsHpFactor = CreateConVar("sm2_pills_hp_factor", "6.0", "Unused pills HP worth = map bonus HP value / this");
	g_hCvarPillsMaxBonus = CreateConVar("sm2_pills_max_bonus", "30", "Unused pills cannot be worth more than this");
	g_hCvarIncapPenalty = CreateConVar("sm2_incap_penalty", "0", "Extra damage bonus penalty for every incap, and for the incaps a survivor had left when they die", _, true, 0.0, true, 1.0);

	g_hCvarSurvivorLimit = FindConVar("survivor_limit");
	g_hCvarSurvivalBonus = FindConVar("vs_survival_bonus");
	g_hCvarTiebreakBonus = FindConVar("vs_tiebreak_bonus");
	g_hCvarDefibPenalty = FindConVar("vs_defib_penalty");

	g_hCvarBonusPerSurvivorMultiplier.AddChangeHook(ConVarChanged_Bonus);
	g_hCvarPermanentHealthProportion.AddChangeHook(ConVarChanged_Bonus);

	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("player_ledge_grab", Event_PlayerLedgeGrab);
	HookEvent("player_ledge_release", Event_PlayerLedgeRelease);
	// Pre, because temphealthfix clears the temp health in its post hook
	HookEvent("player_incapacitated_start", Event_PlayerIncapStart, EventHookMode_Pre);
	HookEvent("player_incapacitated", Event_PlayerIncapped);
	HookEvent("revive_success", Event_ReviveSuccess);
	HookEvent("player_death", Event_PlayerDeath);

	RegConsoleCmd("sm_health", Cmd_Bonus);
	RegConsoleCmd("sm_damage", Cmd_Bonus);
	RegConsoleCmd("sm_bonus", Cmd_Bonus);
	RegConsoleCmd("sm_mapinfo", Cmd_MapInfo);

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
			OnClientPutInServer(i);
	}
}

public void OnPluginEnd()
{
	RestoreDefibValues();
	g_hCvarSurvivalBonus.RestoreDefault();
	g_hCvarTiebreakBonus.RestoreDefault();
}

public void OnMapStart()
{
	CalculateMapBonus();

	g_iLostTempHealth[0] = 0;
	g_iLostTempHealth[1] = 0;
	g_bTiebreakerEligible[0] = false;
	g_bTiebreakerEligible[1] = false;
	g_bTiebreaker = false;
}

public void OnConfigsExecuted()
{
	CalculateMapBonus();
}

public void OnMapEnd()
{
	RestoreDefibValues();
}

public void OnClientPutInServer(int client)
{
	SDKHook(client, SDKHook_OnTakeDamageAlive, OnTakeDamageAlive);
	SDKHook(client, SDKHook_OnTakeDamageAlivePost, OnTakeDamageAlivePost);
}

public Action L4D2_OnEndVersusModeRound(bool countSurvivors)
{
	if (g_bRoundOver)
		return Plugin_Continue;

	int iHalf = GetCurrentHalf();
	int iSurvivors = countSurvivors ? GetSurvivorCount(false) : 0;
	int iBonus = iSurvivors > 0 ? GetTotalBonus() : 0;
	g_iSurvivorBonus[iHalf] = iBonus;
	PayBonus(iBonus);

	if (iBonus > 0)
	{
		FormatEx(g_sSurvivorState[iHalf], sizeof(g_sSurvivorState[]), "%s%i\x01/\x05%i\x01", iSurvivors == g_iTeamSize ? "\x05" : "\x04", iSurvivors, g_iTeamSize);
	}
	else
	{
		strcopy(g_sSurvivorState[iHalf], sizeof(g_sSurvivorState[]), iSurvivors == 0 ? "\x04wiped out\x01" : "\x04bonus depleted\x01");
		g_bTiebreakerEligible[iHalf] = iSurvivors == g_iTeamSize;
	}

	// The game pays this to the team with more infected damage in m_iChapterDamage, or to nobody if it's equal
	if (iHalf == 1 && g_bTiebreakerEligible[0] && g_bTiebreakerEligible[1])
		g_hCvarTiebreakBonus.IntValue = g_iPillWorth;

	CreateTimer(3.0, Timer_PrintRoundEndStats, _, TIMER_FLAG_NO_MAPCHANGE);
	g_bRoundOver = true;

	return Plugin_Continue;
}

public void L4D2_OnEndVersusModeRound_Post()
{
	if (g_bTiebreaker || !GetCurrentHalf() || !g_bTiebreakerEligible[0] || !g_bTiebreakerEligible[1])
		return;

	// The game's own conditions. It always wants four survivors on both teams, so 2v2 and 3v3 have no tiebreaker.
	if (GameRules_GetProp("m_iVersusSurvivalMultiplier", _, 0) != 4
		|| GameRules_GetProp("m_iVersusSurvivalMultiplier", _, 1) != 4
		|| GameRules_GetProp("m_iVersusDefibsUsed", _, 0) != GameRules_GetProp("m_iVersusDefibsUsed", _, 1))
		return;

	int iSurvivorTeam = GameRules_GetProp("m_bAreTeamsFlipped");
	g_iTiebreakerDamage[0] = GameRules_GetProp("m_iChapterDamage", _, 1 - iSurvivorTeam);
	g_iTiebreakerDamage[1] = GameRules_GetProp("m_iChapterDamage", _, iSurvivorTeam);
	g_bTiebreaker = true;
}

// l4d2_penalty_bonus: asks for extra points right before it sets the defib values
public int PBONUS_RequestFinalUpdate(int &iUpdate)
{
	g_bPenaltyBonusSet = true;
	iUpdate += g_iPendingBonus;
	g_iPendingBonus = 0;

	return iUpdate;
}

// Alternate Damage Mechanics: takes the temp health away itself. Not needed for this plugin to work.
public void L4D2_ADM_OnTemporaryHealthSubtracted(int client, int oldHealth, int newHealth)
{
	g_iTempHealth[client] = newHealth;
	g_iLostTempHealth[GetCurrentHalf()] += oldHealth - newHealth;
}

int Native_GetHealthBonus(Handle plugin, int numParams)
{
	return RoundToFloor(GetHealthBonus());
}

int Native_GetDamageBonus(Handle plugin, int numParams)
{
	return RoundToFloor(GetDamageBonus());
}

int Native_GetPillsBonus(Handle plugin, int numParams)
{
	return GetPillsBonus();
}

int Native_GetTotalBonus(Handle plugin, int numParams)
{
	return GetTotalBonus();
}

int Native_GetMaxHealthBonus(Handle plugin, int numParams)
{
	return RoundToFloor(g_fMapHealthBonus);
}

int Native_GetMaxDamageBonus(Handle plugin, int numParams)
{
	return RoundToFloor(g_fMapDamageBonus);
}

int Native_GetMaxPillsBonus(Handle plugin, int numParams)
{
	return g_iPillWorth * g_iTeamSize;
}

void ConVarChanged_Bonus(ConVar convar, const char[] oldValue, const char[] newValue)
{
	CalculateMapBonus();
}

Action Cmd_Bonus(int client, int args)
{
	if (g_bRoundOver || !client || !IsClientInGame(client))
		return Plugin_Handled;

	char sType[16];
	GetCmdArg(1, sType, sizeof(sType));

	int iHalf = GetCurrentHalf();
	float fHealthBonus = GetHealthBonus();
	float fDamageBonus = GetDamageBonus();
	float fPillsBonus = float(GetPillsBonus());
	float fMaxPillsBonus = float(g_iPillWorth * g_iTeamSize);
	float fBonus = fHealthBonus + fDamageBonus + fPillsBonus;
	float fMaxBonus = g_fMapBonus + fMaxPillsBonus;

	if (StrEqual(sType, "full"))
	{
		// R#1 Bonus: 556 <69.5%> [HB: 439 <73.1%> | DB: 117 <58.5%> | Pills: 90 <75.0%>]
		if (iHalf)
		{
			PrintToChat(client, "\x01R\x04#1\x01 Bonus: \x05%d\x01/\x05%d\x01 <\x03%.1f%%\x01> [%s]",
				g_iSurvivorBonus[0], RoundToFloor(fMaxBonus), GetPercent(float(g_iSurvivorBonus[0]), fMaxBonus), g_sSurvivorState[0]);
		}

		PrintToChat(client, "\x01R\x04#%i\x01 Bonus: \x05%d\x01 <\x03%.1f%%\x01> [HB: \x05%d\x01 <\x03%.1f%%\x01> | DB: \x05%d\x01 <\x03%.1f%%\x01> | Pills: \x05%d\x01 <\x03%.1f%%\x01>]",
			iHalf + 1, RoundToFloor(fBonus), GetPercent(fBonus, fMaxBonus),
			RoundToFloor(fHealthBonus), GetPercent(fHealthBonus, g_fMapHealthBonus),
			RoundToFloor(fDamageBonus), GetPercent(fDamageBonus, g_fMapDamageBonus),
			RoundToFloor(fPillsBonus), GetPercent(fPillsBonus, fMaxPillsBonus));
	}
	else if (StrEqual(sType, "lite"))
	{
		// R#1 Bonus: 556 <69.5%>
		PrintToChat(client, "\x01R\x04#%i\x01 Bonus: \x05%d\x01 <\x03%.1f%%\x01>", iHalf + 1, RoundToFloor(fBonus), GetPercent(fBonus, fMaxBonus));
	}
	else
	{
		// R#1 Bonus: 556 <69.5%> [HB: 73% | DB: 58% | Pills: 75%]
		if (iHalf)
			PrintToChat(client, "\x01R\x04#1\x01 Bonus: \x05%d\x01 <\x03%.1f%%\x01>", g_iSurvivorBonus[0], GetPercent(float(g_iSurvivorBonus[0]), fMaxBonus));

		PrintToChat(client, "\x01R\x04#%i\x01 Bonus: \x05%d\x01 <\x03%.1f%%\x01> [HB: \x03%.0f%%\x01 | DB: \x03%.0f%%\x01 | Pills: \x03%.0f%%\x01]",
			iHalf + 1, RoundToFloor(fBonus), GetPercent(fBonus, fMaxBonus),
			GetPercent(fHealthBonus, g_fMapHealthBonus), GetPercent(fDamageBonus, g_fMapDamageBonus), GetPercent(fPillsBonus, fMaxPillsBonus));
	}

	return Plugin_Handled;
}

Action Cmd_MapInfo(int client, int args)
{
	if (client && !IsClientInGame(client))
		return Plugin_Handled;

	float fMaxPillsBonus = float(g_iPillWorth * g_iTeamSize);
	float fMaxBonus = g_fMapBonus + fMaxPillsBonus;

	// [Hybrid Bonus :: 4v4] Map Info
	// Distance: 400
	// Total Bonus: 920 <100.0%>
	// Health Bonus: 600 <65.2%>
	// Damage Bonus: 200 <21.7%>
	// Pills Bonus: 30(max 120) <13.1%>
	// Tiebreaker: 30
	if (!client)
	{
		PrintToServer("[Hybrid Bonus :: %iv%i] Map Info", g_iTeamSize, g_iTeamSize);
		PrintToServer("Distance: %d", g_iMapDistance);
		PrintToServer("Total Bonus: %d <100.0%%>", RoundToFloor(fMaxBonus));
		PrintToServer("Health Bonus: %d <%.1f%%>", RoundToFloor(g_fMapHealthBonus), GetPercent(g_fMapHealthBonus, fMaxBonus));
		PrintToServer("Damage Bonus: %d <%.1f%%>", RoundToFloor(g_fMapDamageBonus), GetPercent(g_fMapDamageBonus, fMaxBonus));
		PrintToServer("Pills Bonus: %d(max %d) <%.1f%%>", g_iPillWorth, RoundToFloor(fMaxPillsBonus), GetPercent(fMaxPillsBonus, fMaxBonus));

		if (g_iTeamSize == 4)
			PrintToServer("Tiebreaker: %d", g_iPillWorth);

		return Plugin_Handled;
	}

	PrintToChat(client, "\x01[\x04Hybrid Bonus\x01 :: \x03%iv%i\x01] Map Info", g_iTeamSize, g_iTeamSize);
	PrintToChat(client, "\x01Distance: \x05%d\x01", g_iMapDistance);
	PrintToChat(client, "\x01Total Bonus: \x05%d\x01 <\x03100.0%%\x01>", RoundToFloor(fMaxBonus));
	PrintToChat(client, "\x01Health Bonus: \x05%d\x01 <\x03%.1f%%\x01>", RoundToFloor(g_fMapHealthBonus), GetPercent(g_fMapHealthBonus, fMaxBonus));
	PrintToChat(client, "\x01Damage Bonus: \x05%d\x01 <\x03%.1f%%\x01>", RoundToFloor(g_fMapDamageBonus), GetPercent(g_fMapDamageBonus, fMaxBonus));
	PrintToChat(client, "\x01Pills Bonus: \x05%d\x01(max \x05%d\x01) <\x03%.1f%%\x01>", g_iPillWorth, RoundToFloor(fMaxPillsBonus), GetPercent(fMaxPillsBonus, fMaxBonus));

	if (g_iTeamSize == 4)
		PrintToChat(client, "\x01Tiebreaker: \x05%d\x01", g_iPillWorth);

	return Plugin_Handled;
}

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		g_iTempHealth[i] = 0;
	}

	// Drops what was counted between the switch to the second half and this event
	g_iLostTempHealth[0] = 0;
	g_iLostTempHealth[1] = 0;

	RestoreDefibValues();
	g_iPendingBonus = 0;
	g_bPenaltyBonusSet = false;
	g_bRoundOver = false;
}

void Event_PlayerLedgeGrab(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	g_iLostTempHealth[GetCurrentHalf()] += L4D2Direct_GetPreIncapHealthBuffer(client);
}

// Fired instead of revive_success when the game lets go of a hanging survivor by itself
void Event_PlayerLedgeRelease(Event event, const char[] name, bool dontBroadcast)
{
	RequestFrame(Frame_RefundLedge, event.GetInt("userid"));
}

void Event_ReviveSuccess(Event event, const char[] name, bool dontBroadcast)
{
	if (event.GetBool("ledge_hang"))
		RequestFrame(Frame_RefundLedge, event.GetInt("subject"));
}

void Frame_RefundLedge(int userid)
{
	int client = GetClientOfUserId(userid);
	if (!IsValidSurvivor(client))
		return;

	// A release close to falling can give more temp health than the ledge grab counted as lost
	g_iLostTempHealth[GetCurrentHalf()] -= L4D2Util_GetMin(GetSurvivorTemporaryHealth(client), L4D2Direct_GetPreIncapHealthBuffer(client));
}

Action Event_PlayerIncapStart(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (IsValidSurvivor(client))
		g_iLostTempHealth[GetCurrentHalf()] += GetSurvivorTemporaryHealth(client);

	return Plugin_Continue;
}

void Event_PlayerIncapped(Event event, const char[] name, bool dontBroadcast)
{
	if (g_hCvarIncapPenalty.BoolValue && IsValidSurvivor(GetClientOfUserId(event.GetInt("userid"))))
		g_iLostTempHealth[GetCurrentHalf()] += GetIncapPenalty();
}

void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (g_bRoundOver || !g_hCvarIncapPenalty.BoolValue || !IsValidSurvivor(client))
		return;

	// Every incap they had left would have cost the penalty and the 30 temp health of the revive
	int iIncapsLeft = 2 - GetSurvivorIncapCount(client);
	if (iIncapsLeft > 0)
		g_iLostTempHealth[GetCurrentHalf()] += iIncapsLeft * (GetIncapPenalty() + 30);
}

/*
	The temp health loss is measured here and not in OnTakeDamage, because damage applied with
	bypassHooks (shotgun FF in l4d2_godframes_control_merge) skips the OnTakeDamage hooks only.
	A hit that incaps never gets here, Event_PlayerIncapStart counts it.
*/
Action OnTakeDamageAlive(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
	// The incap or the ledge grab has already counted all of it
	bool bCounted = !IsSurvivor(victim) || IsIncapacitated(victim) || IsHangingFromLedge(victim);
	g_iTempHealth[victim] = bCounted ? 0 : GetSurvivorTemporaryHealth(victim);

	return Plugin_Continue;
}

void OnTakeDamageAlivePost(int victim, int attacker, int inflictor, float damage, int damagetype)
{
	if (!g_iTempHealth[victim])
		return;

	// A killing hit leaves the temp health as it was
	int iTempHealth = GetClientHealth(victim) > 0 ? GetSurvivorTemporaryHealth(victim) : 0;
	g_iLostTempHealth[GetCurrentHalf()] += g_iTempHealth[victim] - iTempHealth;
	g_iTempHealth[victim] = iTempHealth;
}

Action Timer_PrintRoundEndStats(Handle timer)
{
	float fMaxBonus = g_fMapBonus + float(g_iPillWorth * g_iTeamSize);

	for (int i = 0; i <= GetCurrentHalf(); i++)
	{
		// Round 1 Bonus: 487/1200 <42.7%> [3/4]
		PrintToChatAll("\x01Round \x04%i\x01 Bonus: \x05%d\x01/\x05%d\x01 <\x03%.1f%%\x01> [%s]",
			i + 1, g_iSurvivorBonus[i], RoundToFloor(fMaxBonus), GetPercent(float(g_iSurvivorBonus[i]), fMaxBonus), g_sSurvivorState[i]);
	}

	if (g_bTiebreaker)
	{
		PrintToChatAll("\x03TIEBREAKER\x01: Team \x04#1\x01 - \x05%i\x01, Team \x04#2\x01 - \x05%i\x01", g_iTiebreakerDamage[0], g_iTiebreakerDamage[1]);

		if (g_iTiebreakerDamage[0] == g_iTiebreakerDamage[1])
			PrintToChatAll("\x05Teams have performed absolutely equal! Impossible to decide a clear round winner");
	}

	return Plugin_Stop;
}

void CalculateMapBonus()
{
	g_iTeamSize = g_hCvarSurvivorLimit.IntValue;
	g_hCvarTiebreakBonus.IntValue = 0;

	g_iMapDistance = L4D2_GetMapValueInt("max_distance", L4D_GetVersusMaxCompletionScore());
	L4D_SetVersusMaxCompletionScore(g_iMapDistance);

	float fPermProportion = g_hCvarPermanentHealthProportion.FloatValue;
	float fTempProportion = 1.0 - fPermProportion;

	g_fMapBonus = g_iMapDistance * (g_hCvarBonusPerSurvivorMultiplier.FloatValue * g_iTeamSize);
	g_fMapHealthBonus = g_fMapBonus * fPermProportion;
	g_fMapDamageBonus = g_fMapBonus * fTempProportion;
	g_fMapTempHealth = g_iTeamSize * 100 / fPermProportion * fTempProportion;
	g_fPermHpWorth = g_fMapBonus / g_iTeamSize / 100 * fPermProportion;
	g_fTempHpWorth = g_fMapDamageBonus / g_fMapTempHealth;

	// Rounded to a multiple of 5
	int iPillWorth = RoundToNearest(50 * (g_fPermHpWorth / g_hCvarPillsHpFactor.FloatValue) / 5) * 5;
	g_iPillWorth = L4D2Util_Clamp(iPillWorth, 5, g_hCvarPillsMaxBonus.IntValue);
}

/*
	The engine scores: distance + survivors * vs_survival_bonus - defibs used * vs_defib_penalty.
	The survival bonus can only pay multiples of the survivor count, so the bonus is paid
	as one used defib with a negative penalty instead.
*/
void PayBonus(int iBonus)
{
	g_hCvarSurvivalBonus.IntValue = 0;

	if (iBonus <= 0)
		return;

	// l4d2_penalty_bonus pays through the same values. If it still has to set them, it collects our bonus itself.
	if (LibraryExists("penaltybonus") && !g_bPenaltyBonusSet)
	{
		g_iPendingBonus = iBonus;
		return;
	}

	int iTeam = GameRules_GetProp("m_bAreTeamsFlipped");
	int iDefibsUsed = GameRules_GetProp("m_iVersusDefibsUsed", _, iTeam);
	int iDefibPenalty = g_hCvarDefibPenalty.IntValue;

	// l4d2_penalty_bonus restores its own values
	if (!g_bPenaltyBonusSet)
	{
		g_iDefibTeam = iTeam;
		g_iSavedDefibsUsed = iDefibsUsed;
		g_iSavedDefibPenalty = iDefibPenalty;
	}

	g_hCvarDefibPenalty.IntValue = iDefibsUsed * iDefibPenalty - iBonus;
	GameRules_SetProp("m_iVersusDefibsUsed", 1, _, iTeam);
}

void RestoreDefibValues()
{
	if (g_iDefibTeam == -1)
		return;

	g_hCvarDefibPenalty.IntValue = g_iSavedDefibPenalty;
	GameRules_SetProp("m_iVersusDefibsUsed", g_iSavedDefibsUsed, _, g_iDefibTeam);
	g_iDefibTeam = -1;
}

int GetTotalBonus()
{
	return RoundToFloor(GetHealthBonus() + GetDamageBonus() + float(GetPillsBonus()));
}

float GetHealthBonus()
{
	float fBonus;
	int iSurvivors, iUpright;

	for (int i = 1; i <= MaxClients && iSurvivors < g_iTeamSize; i++)
	{
		if (!IsSurvivor(i))
			continue;

		iSurvivors++;

		if (!IsPlayerAlive(i) || IsIncapacitated(i) || IsHangingFromLedge(i))
			continue;

		iUpright++;

		// The 1 permanent health left after a revive isn't worth anything
		if (!GetSurvivorIncapCount(i))
			fBonus += GetClientHealth(i) * g_fPermHpWorth;
	}

	return fBonus / g_iTeamSize * iUpright;
}

float GetDamageBonus()
{
	int iUpright = GetSurvivorCount(true);
	float fBonus = (g_fMapTempHealth - float(g_iLostTempHealth[GetCurrentHalf()])) * g_fTempHpWorth / g_iTeamSize * iUpright;

	return fBonus > 0.0 ? fBonus : 0.0;
}

int GetPillsBonus()
{
	int iBonus, iSurvivors;

	for (int i = 1; i <= MaxClients && iSurvivors < g_iTeamSize; i++)
	{
		if (!IsSurvivor(i))
			continue;

		iSurvivors++;

		if (IsPlayerAlive(i) && !IsIncapacitated(i) && HasPills(i))
			iBonus += g_iPillWorth;
	}

	return iBonus;
}

// Dead survivors aren't incapacitated, so they count as upright
int GetSurvivorCount(bool bUpright)
{
	int iSurvivors, iCount;

	for (int i = 1; i <= MaxClients && iSurvivors < g_iTeamSize; i++)
	{
		if (!IsSurvivor(i))
			continue;

		iSurvivors++;

		if (bUpright ? !IsIncapacitated(i) && !IsHangingFromLedge(i) : IsPlayerAlive(i))
			iCount++;
	}

	return iCount;
}

bool HasPills(int client)
{
	int iWeapon = GetPlayerWeaponSlot(client, L4D2WeaponSlot_LightHealthItem);
	if (iWeapon == -1)
		return false;

	char sClassname[64];
	GetEdictClassname(iWeapon, sClassname, sizeof(sClassname));
	return StrEqual(sClassname, "weapon_pain_pills");
}

// Temp health every incap costs on top of what the survivor had: 5% of the team's total
int GetIncapPenalty()
{
	return RoundToFloor((g_fMapDamageBonus / 100.0) * 5.0 / g_fTempHpWorth);
}

// 0 in the first half, 1 in the second
int GetCurrentHalf()
{
	return GameRules_GetProp("m_bInSecondHalfOfRound");
}

float GetPercent(float fValue, float fMax)
{
	return fValue / fMax * 100;
}
