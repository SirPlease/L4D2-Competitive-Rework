#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <dhooks>

#define GAMEDATA_FILE "l4d2_ragdoll_tweaks"

#define MAXENTITIES 2048

#define TEAM_SURVIVOR      2
#define TEAM_L4D1_SURVIVOR 4

// Undoes FireBullet's 0.4 (L4D1 passes 1.0).
#define BULLET_FORCE_SCALE 2.5

#define SOLID_BBOX             2
#define FSOLID_NOT_SOLID       0x0004
#define COLLISION_GROUP_DEBRIS 1

// Long enough for the fader to reach every client.
#define FADER_LIFETIME 0.3

ConVar
	g_hCvarGunfireForce,
	g_hCvarBlockTime,
	g_hCvarFadeTime;

ArrayList g_hBodies;

float g_fDeathTime[MAXENTITIES + 1];

int
	g_iLedgeFlagClient,
	g_iOffsetInflictor,
	g_iOffsetAttacker,
	g_iOffsetDamageType;

bool
	g_bScaleRagdollForce,
	g_bScalePlayerForce[MAXPLAYERS + 1],
	g_bBlocking[MAXENTITIES + 1];

public Plugin myinfo =
{
	name = "[L4D2] Ragdoll Tweaks",
	author = "Sir",
	description = "Dead survivors become L4D1 ragdolls (break defibs). SI + Survivor ragdolls react a lot harder to bullets. \n \
		Common ragdolls block Survivors for a limited time and fade out like -lv but faster.",
	version = "1.1",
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

	// 0.21 is how long the shortest death animation blocks in l4d2
	g_hCvarBlockTime = CreateConVar("l4d2_ragdoll_ci_block_time", "0.21", "Most seconds a dead Common Infected can block Survivors. 0 = never blocks, -1 = stock (until its death animation ends).", _, true, -1.0);
	g_hCvarFadeTime = CreateConVar("l4d2_ragdoll_ci_fade_time", "0.5", "Dead Common Infected fade out as soon as they become a ragdoll. This is the most seconds their death animation can delay that. -1 = never fade (stock).", _, true, -1.0);

	g_hBodies = new ArrayList();
	HookEvent("player_death", Event_PlayerDeath);

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
			OnClientPutInServer(i);
	}
}

public void OnMapStart()
{
	g_hBodies.Clear();
}

public void OnClientPutInServer(int client)
{
	g_bScalePlayerForce[client] = false;
	SDKHook(client, SDKHook_Spawn, SDK_OnSpawn);
	SDKHook(client, SDKHook_OnTakeDamagePost, SDK_OnTakeDamagePost);
}

public void OnClientDisconnect(int client)
{
	if (IsClientInGame(client))
		DetachRagdoll(client);
}

/*
	Yes I know, scary OnGameFrame, but it's the only way to keep track of ragdolls that are still blocking or fading.
	Not too expensive, relax.
*/
public void OnGameFrame()
{
	for (int i = g_hBodies.Length - 1; i >= 0; i--)
	{
		int entity = EntRefToEntIndex(g_hBodies.Get(i));
		if (entity == INVALID_ENT_REFERENCE || !UpdateBody(entity))
			g_hBodies.Erase(i);
	}
}

void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	if (event.GetInt("userid"))
		return;

	int entity = event.GetInt("entityid");
	if (entity <= MaxClients || entity > MAXENTITIES || !IsValidEntity(entity))
		return;

	char sClassname[16];
	GetEntityClassname(entity, sClassname, sizeof(sClassname));
	if (!StrEqual(sClassname, "infected"))
		return;

	g_fDeathTime[entity] = GetGameTime();
	g_bBlocking[entity] = true;

	if (UpdateBody(entity))
		g_hBodies.Push(EntIndexToEntRef(entity));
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

/**
 * @brief  Stops the body from blocking and fades it out once it's time for either.
 *
 * @return True while there is still something left to do for this body.
 */
bool UpdateBody(int entity)
{
	float fAge = GetGameTime() - g_fDeathTime[entity];
	float fBlockTime = g_hCvarBlockTime.FloatValue;
	float fFadeTime = g_hCvarFadeTime.FloatValue;

	if (g_bBlocking[entity] && fBlockTime >= 0.0 && fAge >= fBlockTime)
	{
		StopBlocking(entity);
		g_bBlocking[entity] = false;
	}

	if (fFadeTime < 0.0)
		return g_bBlocking[entity] && fBlockTime >= 0.0;

	if (!IsRagdoll(entity))
	{
		if (fAge < fFadeTime)
			return true;

		/*
			Only ragdolls can fade: the client ignores a render mode the server sets on an entity,
			so a body that is still animating would stay fully visible.
		*/
		AcceptEntityInput(entity, "BecomeRagdoll");
	}

	FadeRagdoll(entity);
	return false;
}

/*
	Survivor movement ignores debris, while bullets still hit it like in stock.
	Bodies that already turned into a ragdoll don't block anymore.
*/
void StopBlocking(int entity)
{
	if (IsRagdoll(entity))
		return;

	SetEntityCollisionGroup(entity, COLLISION_GROUP_DEBRIS);
	EntityCollisionRulesChanged(entity);
}

bool IsRagdoll(int entity)
{
	return !!(GetEntProp(entity, Prop_Send, "m_usSolidFlags") & FSOLID_NOT_SOLID);
}

/*
	Ragdolls only exist on the client.
	func_ragdoll_fader is the game's own way to fade them each client fades every ragdoll that touches it.
*/
void FadeRagdoll(int entity)
{
	int fader = CreateEntityByName("func_ragdoll_fader");
	if (fader == -1)
		return;

	float vOrigin[3];
	GetEntPropVector(entity, Prop_Send, "m_vecOrigin", vOrigin);

	// It can't spawn without a brush model.
	DispatchKeyValue(fader, "model", "*1");
	DispatchSpawn(fader);

	// With a brush model the client would test ragdolls against that brush instead of the box.
	SetEntProp(fader, Prop_Send, "m_nModelIndex", 0);

	// Without the trigger flags it only does its work on clients.
	SetEntProp(fader, Prop_Send, "m_usSolidFlags", FSOLID_NOT_SOLID);
	SetEntProp(fader, Prop_Send, "m_nSolidType", SOLID_BBOX);
	SetEntPropVector(fader, Prop_Send, "m_vecMins", view_as<float>({-48.0, -48.0, -48.0}));
	SetEntPropVector(fader, Prop_Send, "m_vecMaxs", view_as<float>({48.0, 48.0, 48.0}));
	TeleportEntity(fader, vOrigin, NULL_VECTOR, NULL_VECTOR);

	char sOutput[48];
	FormatEx(sOutput, sizeof(sOutput), "OnUser1 !self:Kill::%.1f:1", FADER_LIFETIME);
	SetVariantString(sOutput);
	AcceptEntityInput(fader, "AddOutput");
	AcceptEntityInput(fader, "FireUser1");
}
