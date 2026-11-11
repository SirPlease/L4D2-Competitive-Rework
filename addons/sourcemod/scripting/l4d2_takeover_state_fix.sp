#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <dhooks>

/*
	When a survivor switches between a player and a bot, the game respawns the survivor taking over and drops its
	godframes, stagger, get-up and shove fatigue, so going spectator and back cancels them.

	Additionally, when a charger is mid-charge and the player leaves or switches teams, the game kills the bot that replaces it and players abuse this to drop a carried survivor to their death.
	With this plugin instead the bot finishes the charge in a straight line.
	If the player who left joins the infected team again while the bot is mid-charge, they take back the charger to prevent getting a quicker spawn.
*/

#define GAMEDATA "l4d2_takeover_state_fix"

/*
	The anim state's event block: the get-up flags from m_bCharged (+0x158) up to and
	including the stagger direction index (+0x17c), 40 bytes, copied as 10 ints.
*/
#define ANIMSTATE_BLOCK_INTS 10

#define MAX_FIELDS 16
#define MAX_STATE_INTS 48

#define TEAM_INFECTED 3
#define ZC_CHARGER 6

// Charge (2.5s) plus the slam into the ground before the pummel, with margin.
#define CHARGER_SEQUENCE_MAX 6.0

// A run of 4-byte values handed from the replaced survivor to the one taking over.
enum struct Field
{
	bool bAnimState;	// offset into CTerrorPlayerAnimState instead of the player
	int iOffset;
	int iInts;
	bool bAnimation;
}

Field
	g_eFields[MAX_FIELDS];

int
	g_iFields,
	g_iStateInts,
	g_iEventBlock,
	g_iOff_m_PlayerAnimState,
	g_iOff_m_bCharged,
	g_iState[MAXPLAYERS + 1][MAX_STATE_INTS],
	g_iChargerLeaver[MAXPLAYERS + 1],
	g_iChargerLeaverUserId[MAXPLAYERS + 1];

float
	g_fSavedAt[MAXPLAYERS + 1],
	g_fHeldSince[MAXPLAYERS + 1];

bool
	g_bHeldCharger[MAXPLAYERS + 1],
	g_bHeldChargerOffered[MAXPLAYERS + 1];

Handle
	g_hSDKCall_TakeOverZombieBot,
	g_hSDKCall_SetClass;

ConVar
	g_hCvarChargerPummel;

public Plugin myinfo =
{
	name = "[L4D2] Takeover State Fix",
	author = "Sir",
	description = "Carries over staggers, animations, godframes, shove fatigue on bot/player takeover + prevents charger spectate exploit.",
	version = "1.0",
	url = "https://github.com/SirPlease/L4D2-Competitive-Rework"
};

public void OnPluginStart()
{
	GameData hGameData = new GameData(GAMEDATA);
	if (hGameData == null)
		SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA);

	g_iOff_m_PlayerAnimState = GetOffsetOrFail(hGameData, "CTerrorPlayer::m_PlayerAnimState");

	AddField(false, GetOffsetOrFail(hGameData, "CTerrorPlayer::m_invulnerabilityTimer") + 4, 2);
	AddField(false, FindPropOrFail("m_staggerTimer") + 4, 2);
	AddField(false, FindPropOrFail("m_staggerStart"), 3);
	AddField(false, FindPropOrFail("m_staggerDir"), 3);
	AddField(false, FindPropOrFail("m_staggerDist"), 1);
	AddField(false, FindPropOrFail("m_knockdownReason"), 1);
	AddField(false, FindPropOrFail("m_knockdownTimer") + 4, 1);
	AddField(false, FindPropOrFail("m_iShovePenalty"), 1);
	AddField(false, FindPropOrFail("m_flNextShoveTime"), 1);

	g_iEventBlock = g_iStateInts;
	g_iOff_m_bCharged = GetOffsetOrFail(hGameData, "CTerrorPlayerAnimState::m_bCharged");
	AddField(true, g_iOff_m_bCharged, ANIMSTATE_BLOCK_INTS);

	/*
		Continue the get-up/stagger from its exact sequence and frame.
		Its root motion is rotated by the eye yaw, which stays locked until the get-up ends.
		Without it the survivor slides the wrong way.
	*/
	AddField(true, GetOffsetOrFail(hGameData, "CMultiPlayerAnimState::m_eCurrentMainSequenceActivity"), 1, true);
	AddField(true, GetOffsetOrFail(hGameData, "CTerrorPlayerAnimState::m_flMotionCycle"), 4, true);
	AddField(true, GetOffsetOrFail(hGameData, "CMultiPlayerAnimState::m_flEyeYaw"), 4, true);
	AddField(false, FindPropOrFail("m_nSequence"), 1, true);
	AddField(false, FindPropOrFail("m_flCycle"), 1, true);
	AddField(false, FindPropOrFail("m_flPlaybackRate"), 1, true);

	EnableDetourOrFail(hGameData, "SurvivorReplacement::Save", Hook_Pre, SurvivorReplacement_Save_Pre);
	EnableDetourOrFail(hGameData, "SurvivorReplacement::Restore", Hook_Post, SurvivorReplacement_Restore_Post);

	g_hSDKCall_TakeOverZombieBot = PrepSDKCallOrFail(hGameData, "CTerrorPlayer::TakeOverZombieBot", SDKType_CBasePlayer, SDKPass_Pointer);
	g_hSDKCall_SetClass = PrepSDKCallOrFail(hGameData, "CTerrorPlayer::SetClass", SDKType_PlainOldData, SDKPass_Plain);

	delete hGameData;

	g_hCvarChargerPummel = CreateConVar("l4d2_takeover_charger_pummel", "1", "A charger bot that took over mid-charge keeps pummelling the survivor it lands with (0 = it dies as soon as the charge is over).", _, true, 0.0, true, 1.0);

	HookEvent("player_bot_replace", Event_PlayerBotReplace);
	HookEvent("player_team", Event_PlayerTeam);
}

public void OnClientDisconnect(int client)
{
	g_bHeldCharger[client] = false;
	g_bHeldChargerOffered[client] = false;
}

public void OnGameFrame()
{
	for (int iBot = 1; iBot <= MaxClients; iBot++)
	{
		if (!g_bHeldCharger[iBot])
			continue;

		if (!IsPlayerAlive(iBot) || GetClientTeam(iBot) != TEAM_INFECTED)
		{
			g_bHeldCharger[iBot] = false;
			continue;
		}

		if (IsChargerInCharge(iBot) && GetGameTime() - g_fHeldSince[iBot] < CHARGER_SEQUENCE_MAX)
			continue;

		if (g_hCvarChargerPummel.BoolValue && GetEntPropEnt(iBot, Prop_Send, "m_pummelVictim") != -1)
			continue;

		g_bHeldCharger[iBot] = false;
		ForcePlayerSuicide(iBot);
	}
}

void Event_PlayerTeam(Event hEvent, const char[] sName, bool bDontBroadcast)
{
	int iUserId = hEvent.GetInt("userid");
	int iClient = GetClientOfUserId(iUserId);
	if (iClient && !IsFakeClient(iClient) && hEvent.GetInt("team") == TEAM_INFECTED && !hEvent.GetBool("disconnect"))
		RequestFrame(Frame_AfterTeamChange, iUserId);
}

void Event_PlayerBotReplace(Event hEvent, const char[] sName, bool bDontBroadcast)
{
	int iPlayer = GetClientOfUserId(hEvent.GetInt("player"));
	int iBot = GetClientOfUserId(hEvent.GetInt("bot"));
	if (!iPlayer || !iBot || !IsChargerInCharge(iBot))
		return;

	g_bHeldCharger[iBot] = true;
	g_bHeldChargerOffered[iBot] = false;
	g_fHeldSince[iBot] = GetGameTime();
	g_iChargerLeaver[iBot] = iPlayer;
	g_iChargerLeaverUserId[iBot] = GetClientUserId(iPlayer);

	/*
		Changing team kills the replacement bot right after this event, with the leaving player as attacker.
		Which allows us to safely block it.
	*/
	SDKHook(iBot, SDKHook_OnTakeDamage, OnHeldChargerTakeDamage);
	RequestFrame(Frame_AfterBotReplace, GetClientUserId(iBot));

	LockCharge(iBot);
}

Action OnHeldChargerTakeDamage(int iVictim, int &iAttacker, int &iInflictor, float &fDamage, int &iDamageType)
{
	if (iAttacker == g_iChargerLeaver[iVictim] && iInflictor == iAttacker && fDamage >= GetClientHealth(iVictim))
		return Plugin_Handled;

	return Plugin_Continue;
}

void Frame_AfterBotReplace(int iUserId)
{
	int iBot = GetClientOfUserId(iUserId);
	if (!iBot)
		return;

	SDKUnhook(iBot, SDKHook_OnTakeDamage, OnHeldChargerTakeDamage);

	/*
		The game also replaces a living infected player with a bot when they're handed the Tank (CDirector::UpdateTankSpawns).
		That player is still alive on the infected team a frame later, so the charger isn't handed to a joining player.
	*/
	int iLeaver = GetClientOfUserId(g_iChargerLeaverUserId[iBot]);
	bool bStayed = iLeaver && IsClientInGame(iLeaver) && GetClientTeam(iLeaver) == TEAM_INFECTED && IsPlayerAlive(iLeaver) && !GetEntProp(iLeaver, Prop_Send, "m_isGhost");
	g_bHeldChargerOffered[iBot] = !bStayed;
}

/*
	Sloppy workaround to work with nodeathcamskip and other plugins that also rely on the very next frame.
	Will consider a better solution (possibly..)
*/
void Frame_AfterTeamChange(int iUserId)
{
	RequestFrame(Frame_TakeOverHeldCharger, iUserId);
}

void Frame_TakeOverHeldCharger(int iUserId)
{
	int iClient = GetClientOfUserId(iUserId);
	if (!iClient || GetClientTeam(iClient) != TEAM_INFECTED || (IsPlayerAlive(iClient) && !GetEntProp(iClient, Prop_Send, "m_isGhost")))
		return;

	// Only the player who was the initial charger, and only while they stayed connected.
	for (int iBot = 1; iBot <= MaxClients; iBot++)
	{
		if (g_bHeldCharger[iBot] && g_bHeldChargerOffered[iBot] && IsPlayerAlive(iBot) && iUserId == g_iChargerLeaverUserId[iBot])
		{
			TakeOverHeldCharger(iClient, iBot);
			break;
		}
	}
}

/*
	Save runs on the survivor being replaced.
	ReplaceWithBot calls it right before a team change, TakeOverBot right before moving the bot to "spectator".
*/
MRESReturn SurvivorReplacement_Save_Pre(Address pThis, DHookParam hParams)
{
	int iSource = hParams.Get(1);
	if (iSource < 1 || iSource > MaxClients || !IsClientInGame(iSource) || !IsPlayerAlive(iSource))
		return MRES_Ignored;

	Address pAnimState = GetAnimState(iSource);
	for (int i = 0, n = 0; i < g_iFields; i++)
	{
		for (int j = 0; j < g_eFields[i].iInts; j++, n++)
		{
			int iOffset = g_eFields[i].iOffset + j * 4;
			g_iState[iSource][n] = g_eFields[i].bAnimState
				? LoadFromAddress(pAnimState + view_as<Address>(iOffset), NumberType_Int32)
				: GetEntData(iSource, iOffset, 4);
		}
	}

	g_fSavedAt[iSource] = GetGameTime();
	return MRES_Ignored;
}

/*
	Restore respawns the survivor taking over, which clears its godframes, stagger, knockdown and shove timers,
	and it never puts back the get-up animation that Save recorded. Hand all of that over here.
*/
MRESReturn SurvivorReplacement_Restore_Post(Address pThis, DHookParam hParams)
{
	int iSource = hParams.Get(1);
	int iTarget = hParams.Get(2);
	if (iSource < 1 || iSource > MaxClients || iTarget < 1 || iTarget > MaxClients)
		return MRES_Ignored;

	// Save and Restore run back to back in the same frame.
	if (g_fSavedAt[iSource] != GetGameTime())
		return MRES_Ignored;

	g_fSavedAt[iSource] = 0.0;

	if (!IsClientInGame(iTarget) || !IsPlayerAlive(iTarget))
		return MRES_Ignored;

	Address pAnimState = GetAnimState(iTarget);
	bool bAnimation = IsAnimBlockActive(g_iState[iSource], g_iEventBlock);
	for (int i = 0, n = 0; i < g_iFields; i++)
	{
		if (g_eFields[i].bAnimation && !bAnimation)
		{
			n += g_eFields[i].iInts;
			continue;
		}

		for (int j = 0; j < g_eFields[i].iInts; j++, n++)
		{
			int iOffset = g_eFields[i].iOffset + j * 4;
			if (g_eFields[i].bAnimState)
				StoreToAddress(pAnimState + view_as<Address>(iOffset), g_iState[iSource][n], NumberType_Int32);
			else
				SetEntData(iTarget, iOffset, g_iState[iSource][n], 4, true);
		}
	}

	return MRES_Ignored;
}

/*
	Cleared state is all flag bytes (+0x158 to +0x16c) off and the four trailing indices at -1.
	ClearAnimationState never resets +0x15e, so a fresh bot can hold garbage there, and the three
	bytes after the last flag are padding, both are masked out.
*/
bool IsAnimBlockActive(const int[] iState, int iStart)
{
	static const int iMask[ANIMSTATE_BLOCK_INTS] = {-1, 0xFF00FFFF, -1, -1, -1, 0xFF, -1, -1, -1, -1};
	static const int iCleared[ANIMSTATE_BLOCK_INTS] = {0, 0, 0, 0, 0, 0, -1, -1, -1, -1};

	for (int i = 0; i < ANIMSTATE_BLOCK_INTS; i++)
	{
		if ((iState[iStart + i] ^ iCleared[i]) & iMask[i])
			return true;
	}

	return false;
}

void TakeOverHeldCharger(int iClient, int iBot)
{
	g_bHeldCharger[iBot] = false;

	int iOldAbility = GetEntPropEnt(iClient, Prop_Send, "m_customAbility");
	int iOldAbilityRef = (iOldAbility != -1) ? EntIndexToEntRef(iOldAbility) : INVALID_ENT_REFERENCE;

	SDKCall(g_hSDKCall_TakeOverZombieBot, iClient, iBot);

	int iAbility = GetEntPropEnt(iClient, Prop_Send, "m_customAbility");
	iOldAbility = EntRefToEntIndex(iOldAbilityRef);
	if (iOldAbility != INVALID_ENT_REFERENCE && iOldAbility != iAbility)
		RemoveEntity(iOldAbility);

	/*
		We forcibly have to set the player's class, but without the ability, because it needs to inherit the ability from the bot charger.
		SetClass also clears the anim state's event flags that Restore just set for a carry or pummel.
		Without them the charger drops out of its pummel animation, which deals the pummel damage, while the survivor stays pinned so we have to restore the event flags after SetClass.
	*/
	if (GetEntProp(iClient, Prop_Send, "m_zombieClass") != ZC_CHARGER)
	{
		int iHealth = GetClientHealth(iClient), iAnimBlock[ANIMSTATE_BLOCK_INTS];
		Address pAnimBlock = GetAnimState(iClient) + view_as<Address>(g_iOff_m_bCharged);
		for (int i = 0; i < ANIMSTATE_BLOCK_INTS; i++)
			iAnimBlock[i] = LoadFromAddress(pAnimBlock + view_as<Address>(i * 4), NumberType_Int32);

		SDKCall(g_hSDKCall_SetClass, iClient, ZC_CHARGER);

		pAnimBlock = GetAnimState(iClient) + view_as<Address>(g_iOff_m_bCharged);
		for (int i = 0; i < ANIMSTATE_BLOCK_INTS; i++)
			StoreToAddress(pAnimBlock + view_as<Address>(i * 4), iAnimBlock[i], NumberType_Int32);

		int iNewAbility = GetEntPropEnt(iClient, Prop_Send, "m_customAbility");
		if (iNewAbility != iAbility)
		{
			if (iNewAbility != -1)
				RemoveEntity(iNewAbility);

			SetEntPropEnt(iClient, Prop_Send, "m_customAbility", iAbility);
		}

		SetEntityHealth(iClient, iHealth);
	}

	LockCharge(iClient);
}

// We have to freeze the AI charger so they don't curve their charge after takeover.
void LockCharge(int iClient)
{
	if (IsCharging(iClient))
		SetEntityFlags(iClient, GetEntityFlags(iClient) | FL_FROZEN);
}

bool IsCharging(int iClient)
{
	int iAbility = GetEntPropEnt(iClient, Prop_Send, "m_customAbility");
	return iAbility != -1 && GetEntProp(iAbility, Prop_Send, "m_isCharging");
}

/*
	Charging, carrying, or between the end of a carry and the pummel, the game keeps the charger frozen
	until the queued pummel starts.
	NOTE: If a bot replaces a slamming charger it still gets killed and frees the survivor, which is okay with me.
*/
bool IsChargerInCharge(int iClient)
{
	if (GetClientTeam(iClient) != TEAM_INFECTED || !IsPlayerAlive(iClient) || GetEntProp(iClient, Prop_Send, "m_zombieClass") != ZC_CHARGER)
		return false;

	return IsCharging(iClient) || GetEntPropEnt(iClient, Prop_Send, "m_carryVictim") != -1 || (GetEntityFlags(iClient) & FL_FROZEN);
}

Address GetAnimState(int client)
{
	Address pAnimState = view_as<Address>(GetEntData(client, g_iOff_m_PlayerAnimState, 4));
	if (pAnimState == Address_Null)
		ThrowError("Invalid pointer to \"CTerrorPlayer::m_PlayerAnimState\" (client %d).", client);

	return pAnimState;
}

void AddField(bool bAnimState, int iOffset, int iInts, bool bAnimation = false)
{
	g_eFields[g_iFields].bAnimState = bAnimState;
	g_eFields[g_iFields].iOffset = iOffset;
	g_eFields[g_iFields].iInts = iInts;
	g_eFields[g_iFields].bAnimation = bAnimation;
	g_iFields++;
	g_iStateInts += iInts;
}

int GetOffsetOrFail(GameData hGameData, const char[] sName)
{
	int iOffset = hGameData.GetOffset(sName);
	if (iOffset == -1)
		SetFailState("Missing offset \"%s\"", sName);

	return iOffset;
}

int FindPropOrFail(const char[] sProp)
{
	int iOffset = FindSendPropInfo("CTerrorPlayer", sProp);
	if (iOffset <= 0)
		SetFailState("Could not find netprop: CTerrorPlayer->%s", sProp);

	return iOffset;
}

void EnableDetourOrFail(GameData hGameData, const char[] sName, HookMode eMode, DHookCallback fnCallback)
{
	DynamicDetour hDetour = DynamicDetour.FromConf(hGameData, sName);
	if (!hDetour || !hDetour.Enable(eMode, fnCallback))
		SetFailState("Failed to detour \"%s\"", sName);

	delete hDetour;
}

Handle PrepSDKCallOrFail(GameData hGameData, const char[] sName, SDKType eParam, SDKPassMethod ePass)
{
	StartPrepSDKCall(SDKCall_Player);
	if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, sName))
		SetFailState("Missing signature \"%s\"", sName);

	PrepSDKCall_AddParameter(eParam, ePass);
	return EndPrepSDKCall();
}
