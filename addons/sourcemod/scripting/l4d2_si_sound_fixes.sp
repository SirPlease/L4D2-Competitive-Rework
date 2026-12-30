#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <dhooks>

/*
	Special Infected voice lines often go unheard. A hard landing cuts off the current line and holds the next one back
	for 1s, a pain line keeps the Smoker/Boomer/Spitter/Charger idle lines away for up to ~5s, and the game only sends voice
	lines to Survivors in the speaker's PAS, which often misses Survivors around a corner or on another floor.
	This plugin keeps voice lines through landings, brings idle lines back once a pain line ends, and also sends voice lines
	to every Survivor within range.
*/

#define GAMEDATA_FILE "l4d2_si_sound_fixes"

#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3

#define ZC_SMOKER  1
#define ZC_BOOMER  2
#define ZC_SPITTER 4
#define ZC_CHARGER 6

// CountdownTimer layout: vtable, m_duration, m_timestamp.
#define TIMER_DURATION  4
#define TIMER_TIMESTAMP 8

// Vocalize without a cooldown blocks the next voice line for the clip's length plus this.
#define VOCALIZE_PADDING 0.2

enum struct PainClip
{
	char sample[64];
	float length;
}

/*
	Lengths of every wav the Smoker/Boomer/Spitter/Charger "Pain" soundscripts play, read from the game's own files.
	The Linux dedicated engine can't measure clips (SV_GetSoundDuration always returns 0).
*/
PainClip g_PainClips[] =
{
	{"player/smoker/voice/pain/smoker_pain_02.wav",             1.054},
	{"player/smoker/voice/pain/smoker_pain_03.wav",             1.313},
	{"player/smoker/voice/pain/smoker_pain_04.wav",             1.293},
	{"player/smoker/voice/pain/smoker_pain_05.wav",             1.406},
	{"player/smoker/voice/pain/smoker_pain_06.wav",             1.654},
	{"player/smoker/voice/pain/smoker_painshort_01.wav",        0.604},
	{"player/smoker/voice/pain/smoker_painshort_02.wav",        0.581},
	{"player/smoker/voice/pain/smoker_painshort_03.wav",        0.451},
	{"player/smoker/voice/pain/smoker_painshort_04.wav",        0.566},
	{"player/smoker/voice/pain/smoker_painshort_05.wav",        0.548},
	{"player/smoker/voice/pain/smoker_painshort_06.wav",        0.869},
	{"player/boomer/voice/pain/female_boomer_painshort_02.wav", 0.622},
	{"player/boomer/voice/pain/female_boomer_painshort_03.wav", 0.603},
	{"player/boomer/voice/pain/female_boomer_painshort_04.wav", 0.717},
	{"player/boomer/voice/pain/female_boomer_painshort_05.wav", 0.625},
	{"player/boomer/voice/pain/female_boomer_painshort_06.wav", 0.582},
	{"player/boomer/voice/pain/female_boomer_painshort_07.wav", 0.435},
	{"player/boomer/voice/pain/female_boomer_shoved_03.wav",    1.485},
	{"player/boomer/voice/pain/female_boomer_shoved_04.wav",    1.848},
	{"player/boomer/voice/pain/female_boomer_shoved_05.wav",    1.188},
	{"player/boomer/voice/pain/female_boomer_shoved_06.wav",    2.426},
	{"player/boomer/voice/pain/female_boomer_shoved_07.wav",    1.708},
	{"player/boomer/voice/pain/male_boomer_painshort_02.wav",   0.753},
	{"player/boomer/voice/pain/male_boomer_painshort_03.wav",   0.573},
	{"player/boomer/voice/pain/male_boomer_painshort_04.wav",   0.615},
	{"player/boomer/voice/pain/male_boomer_painshort_05.wav",   0.496},
	{"player/boomer/voice/pain/male_boomer_painshort_06.wav",   0.461},
	{"player/boomer/voice/pain/male_boomer_painshort_07.wav",   0.442},
	{"player/boomer/voice/pain/male_boomer_shoved_03.wav",      2.138},
	{"player/boomer/voice/pain/male_boomer_shoved_04.wav",      1.537},
	{"player/boomer/voice/pain/male_boomer_shoved_05.wav",      1.624},
	{"player/boomer/voice/pain/male_boomer_shoved_06.wav",      1.738},
	{"player/boomer/voice/pain/male_boomer_shoved_07.wav",      2.162},
	{"player/spitter/voice/pain/spitter_pain_01.wav",           0.728},
	{"player/spitter/voice/pain/spitter_pain_02.wav",           0.660},
	{"player/spitter/voice/pain/spitter_pain_03.wav",           0.587},
	{"player/spitter/voice/pain/spitter_painshort_01.wav",      0.444},
	{"player/spitter/voice/pain/spitter_painshort_02.wav",      0.851},
	{"player/spitter/voice/pain/spitter_painshort_03.wav",      0.496},
	{"player/charger/voice/pain/charger_pain_01.wav",           0.591},
	{"player/charger/voice/pain/charger_pain_02.wav",           0.773},
	{"player/charger/voice/pain/charger_pain_03.wav",           0.845},
	{"player/charger/voice/pain/charger_pain_04.wav",           0.596},
	{"player/charger/voice/pain/charger_pain_05.wav",           0.707},
	{"player/charger/voice/pain/charger_pain_06.wav",           0.890}
};

ConVar
	g_hCvarLanding,
	g_hCvarDamageIdle,
	g_hCvarEarshot;

int
	g_iVocalizeTimer,
	g_iZombieSoundTimer;

bool g_bPainLine[MAXPLAYERS + 1];

float
	g_fSavedDuration[MAXPLAYERS + 1],
	g_fSavedTimestamp[MAXPLAYERS + 1],
	g_fPainLength[MAXPLAYERS + 1];

StringMap g_hPainLengths;

public Plugin myinfo =
{
	name = "[L4D2] Special Infected Sound Fixes",
	author = "Sir, Alan",
	description = "Makes Special Infected voice lines more consistent and audible to nearby Survivors.",
	version = "1.1",
	url = "https://github.com/SirPlease/L4D2-Competitive-Rework"
};

public void OnPluginStart()
{
	GameData hGameData = new GameData(GAMEDATA_FILE);
	if (hGameData == null)
		SetFailState("Missing gamedata \""...GAMEDATA_FILE..."\"");

	g_iVocalizeTimer = GetOffsetOrFail(hGameData, "CTerrorPlayer::m_vocalizeTimer");
	g_iZombieSoundTimer = GetOffsetOrFail(hGameData, "CTerrorPlayer::m_zombieSoundTimer");

	SetupDetour(hGameData, "CTerrorPlayer::Vocalize", DTR_Vocalize_Pre, DTR_Vocalize_Post);
	SetupDetour(hGameData, "CTerrorPlayer::OnFallDamage", DTR_OnFallDamage_Pre, DTR_OnFallDamage_Post);

	delete hGameData;

	g_hPainLengths = new StringMap();
	for (int i = 0; i < sizeof(g_PainClips); i++)
		g_hPainLengths.SetValue(g_PainClips[i].sample, g_PainClips[i].length);

	g_hCvarLanding = CreateConVar("l4d2_si_sound_landing", "1", "Hard landings don't cut off or delay Special Infected voice lines.", _, true, 0.0, true, 1.0);
	g_hCvarDamageIdle = CreateConVar("l4d2_si_sound_damage_idle", "1", "Smoker, Boomer, Spitter and Charger idle lines resume right after a pain line, like the Jockey's.", _, true, 0.0, true, 1.0);
	g_hCvarEarshot = CreateConVar("l4d2_si_sound_earshot", "1500.0", "Send Special Infected voice lines to Survivors within this many units, even when outside the game's earshot (PAS) system. 0 = off.", _, true, 0.0);

	AddNormalSoundHook(Hook_NormalSound);
}

MRESReturn DTR_Vocalize_Pre(int client, DHookParam hParams)
{
	g_bPainLine[client] = false;
	if (!g_hCvarDamageIdle.BoolValue || !IsInfected(client) || !UsesIdleTimer(client))
		return MRES_Ignored;

	// Parameters can't be trusted anymore in the post hook (Vocalize reuses their stack slots), so decide here.
	char sSound[64];
	hParams.GetString(1, sSound, sizeof(sSound));
	g_bPainLine[client] = StrContains(sSound, "Zombie.Pain") != -1;
	g_fPainLength[client] = 0.0;
	return MRES_Ignored;
}

MRESReturn DTR_Vocalize_Post(int client, DHookParam hParams)
{
	if (!g_bPainLine[client])
		return MRES_Ignored;

	g_bPainLine[client] = false;

	/*
		A pain line replaces the idle line on the voice channel, but the next idle line still waits for the idle timer (up to ~5s).
		Let it come back once the pain clip has finished. Windows already holds every voice line that long; on Linux the
		game thinks the clip is 0s long, so without the clip's length the idle line would cut the pain line 0.2s in.
	*/
	float fDelay = g_fPainLength[client] > 0.0 ? g_fPainLength[client] + VOCALIZE_PADDING : 0.0;
	SetEntDataFloat(client, g_iZombieSoundTimer + TIMER_TIMESTAMP, GetGameTime() + fDelay, true);
	return MRES_Ignored;
}

MRESReturn DTR_OnFallDamage_Pre(int client, DHookParam hParams)
{
	if (g_hCvarLanding.BoolValue && IsInfected(client))
	{
		g_fSavedDuration[client] = GetEntDataFloat(client, g_iVocalizeTimer + TIMER_DURATION);
		g_fSavedTimestamp[client] = GetEntDataFloat(client, g_iVocalizeTimer + TIMER_TIMESTAMP);
	}

	return MRES_Ignored;
}

MRESReturn DTR_OnFallDamage_Post(int client, DHookParam hParams)
{
	// OnFallDamage holds every voice line back by 1s after a hard landing, even though infected take no fall damage from it.
	if (g_hCvarLanding.BoolValue && IsInfected(client))
	{
		SetEntDataFloat(client, g_iVocalizeTimer + TIMER_DURATION, g_fSavedDuration[client], true);
		SetEntDataFloat(client, g_iVocalizeTimer + TIMER_TIMESTAMP, g_fSavedTimestamp[client], true);
	}

	return MRES_Ignored;
}

Action Hook_NormalSound(int clients[MAXPLAYERS], int &numClients, char sample[PLATFORM_MAX_PATH], int &entity, int &channel, float &volume, int &level, int &pitch, int &flags, char soundEntry[PLATFORM_MAX_PATH], int &seed)
{
	if (entity < 1 || entity > MaxClients || !IsInfected(entity))
		return Plugin_Continue;

	if (channel == SNDCHAN_VOICE)
	{
		/*
			A hard landing (CTerrorGameRules::FlPlayerFallDamage) plays common/null.wav on the voice channel,
			which cuts off whatever voice line the Special Infected was playing.
			We use the health check because we want the null.wav to still play when the Infected is about to die as it needs to prevent alive sounds from playing.
		*/
		if (StrContains(sample, "common/null.wav", false) != -1)
			return g_hCvarLanding.BoolValue && IsPlayerAlive(entity) && GetClientHealth(entity) > 0 && !GetEntProp(entity, Prop_Send, "m_isGhost") ? Plugin_Stop : Plugin_Continue;

		// Vocalize emits its sound before returning, so this is the clip a pain line in progress picked.
		if (g_bPainLine[entity])
		{
			char sKey[PLATFORM_MAX_PATH];
			strcopy(sKey, sizeof(sKey), sample);
			for (int i = 0; sKey[i] != '\0'; i++)
				sKey[i] = CharToLower(sKey[i]);

			g_hPainLengths.GetValue(sKey, g_fPainLength[entity]);
		}
	}

	float fRange = g_hCvarEarshot.FloatValue;
	if (fRange <= 0.0 || StrContains(sample, "/voice/", false) == -1)
		return Plugin_Continue;

	/*
		The game only sends voice lines to players in the speaker's PAS, so Survivors around a corner or on another floor
		often get nothing. Add every Survivor in range; the client still lowers the volume for distance and walls.
	*/
	float vOrigin[3], vPos[3];
	GetClientAbsOrigin(entity, vOrigin);
	fRange *= fRange;

	bool bAdded = false;
	for (int i = 1; i <= MaxClients && numClients < MAXPLAYERS; i++)
	{
		if (!IsClientInGame(i) || IsFakeClient(i) || GetClientTeam(i) != TEAM_SURVIVOR)
			continue;

		GetClientAbsOrigin(i, vPos);
		if (GetVectorDistance(vOrigin, vPos, true) > fRange || IsRecipient(i, clients, numClients))
			continue;

		clients[numClients++] = i;
		bAdded = true;
	}

	return bAdded ? Plugin_Changed : Plugin_Continue;
}

void SetupDetour(GameData hGameData, const char[] sName, DHookCallback pre, DHookCallback post)
{
	DynamicDetour hDetour = DynamicDetour.FromConf(hGameData, sName);
	if (hDetour == null)
		SetFailState("Missing detour setup for \"%s\" in \""...GAMEDATA_FILE..."\"", sName);

	if (!hDetour.Enable(Hook_Pre, pre) || !hDetour.Enable(Hook_Post, post))
		SetFailState("Failed to detour \"%s\"", sName);

	delete hDetour;
}

int GetOffsetOrFail(GameData hGameData, const char[] sKey)
{
	int iOffset = hGameData.GetOffset(sKey);
	if (iOffset == -1)
		SetFailState("Missing offset \"%s\" in \""...GAMEDATA_FILE..."\"", sKey);

	return iOffset;
}

bool IsRecipient(int client, const int[] clients, int numClients)
{
	for (int i = 0; i < numClients; i++)
	{
		if (clients[i] == client)
			return true;
	}

	return false;
}

// Classes whose idle lines come from CTerrorPlayer::UpdateZombieSounds (the Jockey's come from UpdateLeap).
bool UsesIdleTimer(int client)
{
	switch (GetEntProp(client, Prop_Send, "m_zombieClass"))
	{
		case ZC_SMOKER, ZC_BOOMER, ZC_SPITTER, ZC_CHARGER:
			return true;
	}

	return false;
}

// A detour's "this" is always a player index; the sound hook range-checks its entity first.
bool IsInfected(int client)
{
	return IsClientInGame(client) && GetClientTeam(client) == TEAM_INFECTED;
}
