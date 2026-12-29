#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdkhooks>
#include <dhooks>

#define GAMEDATA_FILE "l4d2_ragdoll_tweaks"

#define TEAM_SURVIVOR      2
#define TEAM_L4D1_SURVIVOR 4

// Undoes FireBullet's 0.4 (L4D1 passes 1.0).
#define BULLET_FORCE_SCALE 2.5

ConVar g_hCvarGunfireForce;

int
	g_iLedgeFlagClient,
	g_iOffsetInflictor,
	g_iOffsetAttacker,
	g_iOffsetDamageType;

bool
	g_bScaleRagdollForce,
	g_bScalePlayerForce[MAXPLAYERS + 1];

public Plugin myinfo =
{
	name = "[L4D2] Ragdoll Tweaks",
	author = "Sir",
	description = "Dead survivors become L4D1 ragdolls (break defibs). SI + Survivor ragdolls react a lot harder to bullets.",
	version = "1.0",
	url = "https://github.com/SirPlease/L4D2-Competitive-Rework"
};

public void OnPluginStart()
{
	GameData hGameData = new GameData(GAMEDATA_FILE);
	if (hGameData == null)
		SetFailState("Missing gamedata \""...GAMEDATA_FILE..."\"");

	g_iOffsetInflictor = GetOffsetOrFail(hGameData, "CTakeDamageInfo::m_hInflictor");
	g_iOffsetAttacker = GetOffsetOrFail(hGameData, "CTakeDamageInfo::m_hAttacker");
	g_iOffsetDamageType = GetOffsetOrFail(hGameData, "CTakeDamageInfo::m_bitsDamageType");

	DynamicDetour hDetour = DynamicDetour.FromConf(hGameData, "CTerrorPlayer::CreateRagdollEntity");
	if (hDetour == null)
		SetFailState("Failed to set up detour \"CTerrorPlayer::CreateRagdollEntity\"");

	if (!hDetour.Enable(Hook_Pre, DTR_CreateRagdollEntity_Pre) || !hDetour.Enable(Hook_Post, DTR_CreateRagdollEntity_Post))
		SetFailState("Failed to enable detour \"CTerrorPlayer::CreateRagdollEntity\"");

	delete hGameData;

	g_hCvarGunfireForce = CreateConVar("l4d2_ragdoll_gunfire_force", "20.0", "Multiplier on the ragdoll force of players killed by Survivor gunfire (applied on top of matching L4D1's 2.5x)", _, true, 0.0);

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
			OnClientPutInServer(i);
	}
}

public void OnClientPutInServer(int client)
{
	g_bScalePlayerForce[client] = false;
	SDKHook(client, SDKHook_Spawn, SDK_OnSpawn);
	SDKHook(client, SDKHook_OnTakeDamagePost, SDK_OnTakeDamagePost);
}

public void OnClientDisconnect(int client)
{
	// Also called for clients that never finished connecting, which have no player entity yet.
	if (IsClientInGame(client))
		DetachRagdoll(client);
}

Action SDK_OnSpawn(int client)
{
	g_bScalePlayerForce[client] = false;
	DetachRagdoll(client);
	return Plugin_Continue;
}

/*
	The client builds the visible body from the player's own m_vecForce, not the cs_ragdoll's. CBasePlayer::Event_Killed
	sets it after CreateRagdollEntity has run, so it can only be scaled once the killing damage is done.
*/
void SDK_OnTakeDamagePost(int victim, int attacker, int inflictor, float damage, int damagetype)
{
	if (!g_bScalePlayerForce[victim])
		return;

	g_bScalePlayerForce[victim] = false;
	ScaleForce(victim);
}

MRESReturn DTR_CreateRagdollEntity_Pre(int client, DHookParam hParams)
{
	g_iLedgeFlagClient = 0;

	DetachRagdoll(client);
	g_bScaleRagdollForce = IsScaledGunfire(hParams);

	int iTeam = GetClientTeam(client);
	if (iTeam != TEAM_SURVIVOR && iTeam != TEAM_L4D1_SURVIVOR)
		return MRES_Ignored;

	if (GetEntProp(client, Prop_Send, "m_isFallingFromLedge"))
		return MRES_Ignored;

	// Survivors only get a cs_ragdoll instead of the death model while falling from a ledge.
	SetEntProp(client, Prop_Send, "m_isFallingFromLedge", 1);
	g_iLedgeFlagClient = client;
	return MRES_Ignored;
}

MRESReturn DTR_CreateRagdollEntity_Post(int client, DHookParam hParams)
{
	if (g_iLedgeFlagClient == client)
	{
		SetEntProp(client, Prop_Send, "m_isFallingFromLedge", 0);
		g_iLedgeFlagClient = 0;
	}

	if (g_bScaleRagdollForce)
	{
		g_bScaleRagdollForce = false;
		g_bScalePlayerForce[client] = true;

		int iRagdoll = GetEntPropEnt(client, Prop_Send, "m_hRagdoll");
		if (iRagdoll != -1)
			ScaleForce(iRagdoll);
	}

	return MRES_Ignored;
}

/*
	A player owns one cs_ragdoll and reuses it on their next death. Respawning or leaving the server deletes it, so a
	detached body stays until CCSRagdoll::PruneThink removes it.
*/
void DetachRagdoll(int client)
{
	if (GetEntPropEnt(client, Prop_Send, "m_hRagdoll") != -1)
		SetEntPropEnt(client, Prop_Send, "m_hRagdoll", -1);
}

bool IsScaledGunfire(DHookParam hParams)
{
	int iDamageType = hParams.GetObjectVar(1, g_iOffsetDamageType, ObjectValueType_Int);

	// Explosive ammo adds DMG_PHYSGUN and already uses its own force cvar.
	if (!(iDamageType & DMG_BULLET) || (iDamageType & DMG_PHYSGUN))
		return false;

	int iInflictor = hParams.GetObjectVar(1, g_iOffsetInflictor, ObjectValueType_Ehandle);
	if (iInflictor < 1 || iInflictor > MaxClients)
		return false;

	// Survivor weapons pass the survivor as inflictor and attacker, while mounted guns and miniguns pass the gun.
	return iInflictor == hParams.GetObjectVar(1, g_iOffsetAttacker, ObjectValueType_Ehandle);
}

int GetOffsetOrFail(GameData hGameData, const char[] sName)
{
	int iOffset = hGameData.GetOffset(sName);
	if (iOffset == -1)
		SetFailState("Missing offset \"%s\"", sName);

	return iOffset;
}

void ScaleForce(int entity)
{
	float vForce[3];
	GetEntPropVector(entity, Prop_Send, "m_vecForce", vForce);
	ScaleVector(vForce, BULLET_FORCE_SCALE * g_hCvarGunfireForce.FloatValue);
	SetEntPropVector(entity, Prop_Send, "m_vecForce", vForce);
}
