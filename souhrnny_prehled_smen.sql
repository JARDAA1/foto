-- ============================================================
-- SOUHRNNÝ PŘEHLED SMĚN ZA OBDOBÍ
-- Alternativa k aplikační sestavě OKbase (OKsystem a.s.)
--
-- Platforma : MS SQL Server 2012+
-- Popis     : Dynamická pivotová sestava – plán směn na měsíc
--             za zaměstnance, seskupeno dle org. jednotky
--             a pracovního režimu (Nerovnoměrný / Rovnoměrný).
--             Výstupní sloupce: Pracoviste | Rezim | Zamestnanec
--                               | 1. | 2. | … | N. | Fond
--             Fond = počet pracovních směn / celkem hodin
--
-- MAPOVÁNÍ  : V sekci "MAPOVÁNÍ TABULEK" níže přizpůsobte
--             názvy tabulek a sloupců dle vaší OKbase databáze.
-- ============================================================

SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;   -- sestava, zápis nepotřebujeme

-- ============================================================
-- 1. VSTUPNÍ PARAMETRY
-- ============================================================
DECLARE @DatumOd     DATE           = '2026-04-01';
DECLARE @DatumDo     DATE           = '2026-04-30';

-- Filtr pracoviště/org. jednotky – NULL = vše
DECLARE @OrgFilter   NVARCHAR(500)  = NULL;         -- např. N'I.Chirurgická klinika'

-- Kódy směn, které se NEZAPOČÍTÁVAJÍ do fondu
-- (dovolená, náhradní volno apod.) – rozšiřte dle potřeby
DECLARE @IgnoreFond  NVARCHAR(MAX)  = N'''Dov'',''Dov1'',''Dov4'',''Dov8'',''NV'',''SN'',''PN''';

-- ============================================================
-- 2. ODVOZENÉ PROMĚNNÉ
-- ============================================================
DECLARE @PocetDni    INT            = DAY(EOMONTH(@DatumOd));

-- ============================================================
-- 3. KONTROLA PARAMETRŮ
-- ============================================================
IF @DatumOd > @DatumDo
BEGIN
    RAISERROR(N'Chyba: @DatumOd musí být menší nebo roven @DatumDo.', 16, 1);
    RETURN;
END
IF MONTH(@DatumOd) <> MONTH(@DatumDo) OR YEAR(@DatumOd) <> YEAR(@DatumDo)
BEGIN
    RAISERROR(N'Upozornění: Sestava je optimalizována pro rozsah v rámci jednoho měsíce.', 10, 1);
END

-- ============================================================
-- 4. DYNAMICKÉ SESTAVENÍ PIVOT SLOUPCŮ
-- ============================================================
DECLARE @PivotCols   NVARCHAR(MAX) = N'';   -- pro PIVOT IN (...)
DECLARE @SelectCols  NVARCHAR(MAX) = N'';   -- pro SELECT s ISNULL
DECLARE @i           INT           = 1;

WHILE @i <= @PocetDni
BEGIN
    SET @PivotCols  += CASE WHEN @i > 1 THEN N',' ELSE N'' END
                     + QUOTENAME(@i);

    SET @SelectCols += N'
       ,ISNULL(pvt.' + QUOTENAME(@i) + N', N'''') AS '
                     + QUOTENAME(CAST(@i AS NVARCHAR(2)) + N'.');

    SET @i += 1;
END

-- ============================================================
-- 5. SESTAVENÍ HLAVNÍHO SQL
-- ============================================================
/*
   ============================================================
   MAPOVÁNÍ TABULEK – upravte dle vaší OKbase databáze:
   ------------------------------------------------------------
   [dbo].[PLAN_SMENY]          tabulka plánu směn
                                Klíčové sloupce:
                                  ZAM_ID       – ID zaměstnance
                                  DATUM        – datum směny (DATE / DATETIME)
                                  TYP_SMENY_ID – FK na číselník typů směn

   [dbo].[TYP_SMENY]           číselník typů/druhů směn
                                Klíčové sloupce:
                                  ID           – PK
                                  KOD          – zkratka (DEN, NOC, R6Z…)
                                  DELKA_HOD    – délka směny v hodinách (DECIMAL)

   [dbo].[ZAMESTNANEC]         kmenová data zaměstnance
                                Klíčové sloupce:
                                  ZAM_ID       – PK
                                  PRIJMENI     – příjmení
                                  JMENO        – jméno
                                  (OS_CISLO    – osobní číslo, volitelné)

   [dbo].[ZAM_PRACOVISTE_HIST] zařazení zaměstnance na pracovišti (s historií)
                                Klíčové sloupce:
                                  ZAM_ID          – FK na zaměstnance
                                  PRACOVISTE_ID   – FK na pracoviště
                                  DAT_OD          – platnost od
                                  DAT_DO          – platnost do (NULL = dosud)

   [dbo].[PRACOVISTE]          číselník pracovišť / org. jednotek
                                Klíčové sloupce:
                                  ID           – PK
                                  NAZEV        – název pracoviště

   [dbo].[ZAM_REZIM]           pracovní režim zaměstnance (s historií)
                                Klíčové sloupce:
                                  ZAM_ID       – FK na zaměstnance
                                  TYP_REZIMU   – kód: 'N'/'NER'/'NEQ' = nerovnoměrný
                                                      'R'/'ROV'/'EQ'  = rovnoměrný
                                  DAT_OD       – platnost od
                                  DAT_DO       – platnost do (NULL = dosud)
   ============================================================
*/

DECLARE @SQL NVARCHAR(MAX) = N'
;WITH

-- ----------------------------------------------------------------
-- A) Základní data: všechny záznamy plánu směn v daném období
-- ----------------------------------------------------------------
SmenyCTE AS
(
    SELECT
          org.NAZEV                                        AS Pracoviste
        , CASE
              WHEN UPPER(LTRIM(RTRIM(rez.TYP_REZIMU)))
                   IN (N''N'',N''NER'',N''NEQ'',N''0'',N''NEROVNOMERNY'')
              THEN N''Nerovnoměrný režim''
              ELSE N''Rovnoměrný režim''
          END                                             AS RezimNazev
        , CASE
              WHEN UPPER(LTRIM(RTRIM(rez.TYP_REZIMU)))
                   IN (N''N'',N''NER'',N''NEQ'',N''0'',N''NEROVNOMERNY'')
              THEN 1
              ELSE 2
          END                                             AS RezimSort
        , zam.ZAM_ID
        , RTRIM(zam.PRIJMENI) + N'' '' + RTRIM(zam.JMENO) AS Zamestnanec
        , DAY(ps.DATUM)                                   AS Den
        , RTRIM(ts.KOD)                                   AS KodSmeny
        , ISNULL(ts.DELKA_HOD, 0)                        AS DelkaHodin
        , CASE WHEN DATEPART(WEEKDAY,
                    DATEADD(DAY, @@DATEFIRST - 2, ps.DATUM)) % 7
                    IN (0, 6)
               THEN 1 ELSE 0
          END                                             AS JeVikend
    FROM      dbo.PLAN_SMENY            ps               -- << UPRAVIT název tabulky
    JOIN      dbo.TYP_SMENY             ts
                ON  ts.ID              = ps.TYP_SMENY_ID -- << UPRAVIT vazební sloupce
    JOIN      dbo.ZAMESTNANEC           zam
                ON  zam.ZAM_ID         = ps.ZAM_ID
    JOIN      dbo.ZAM_PRACOVISTE_HIST   zph
                ON  zph.ZAM_ID         = zam.ZAM_ID
               AND  ps.DATUM BETWEEN zph.DAT_OD
                                AND ISNULL(zph.DAT_DO, ''9999-12-31'')
    JOIN      dbo.PRACOVISTE            org
                ON  org.ID             = zph.PRACOVISTE_ID
    JOIN      dbo.ZAM_REZIM             rez
                ON  rez.ZAM_ID         = zam.ZAM_ID
               AND  ps.DATUM BETWEEN rez.DAT_OD
                                AND ISNULL(rez.DAT_DO, ''9999-12-31'')
    WHERE ps.DATUM BETWEEN ''' + CONVERT(NVARCHAR(10), @DatumOd, 120) + N'''
                       AND ''' + CONVERT(NVARCHAR(10), @DatumDo, 120) + N''''
    + CASE
        WHEN @OrgFilter IS NOT NULL
        THEN N'
      AND org.NAZEV = N''' + REPLACE(@OrgFilter, N'''', N'''''') + N''''
        ELSE N''
      END
+ N'
),

-- ----------------------------------------------------------------
-- B) Fond: počet pracovních směn + celkové hodiny na zaměstnance.
--    Záznamy s kódy v @IgnoreFond (dovolená apod.) jsou vyloučeny.
-- ----------------------------------------------------------------
FondCTE AS
(
    SELECT
          ZAM_ID
        , COUNT(*)                                        AS PocetSmen
        , SUM(DelkaHodin)                                 AS CelkHodin
    FROM  SmenyCTE
    WHERE KodSmeny NOT IN (' + @IgnoreFond + N')
    GROUP BY ZAM_ID
),

-- ----------------------------------------------------------------
-- C) Pokud má zaměstnanec v jeden den více záznamů (přesčas apod.),
--    sloučíme kódy čárkou. Na SQL Server 2017+ se použije STRING_AGG,
--    na starších verzích FOR XML PATH – odkomentujte příslušnou větev.
-- ----------------------------------------------------------------
DenSmenyAgg AS
(
    SELECT
          ZAM_ID
        , Pracoviste
        , RezimNazev
        , RezimSort
        , Zamestnanec
        , Den
        -- SQL Server 2017+:
        , STRING_AGG(KodSmeny, N'' '') WITHIN GROUP (ORDER BY KodSmeny) AS KodSmeny
        -- SQL Server 2012–2016 (odkomentujte místo řádku výše):
        -- , STUFF((SELECT N'' '' + sub.KodSmeny
        --          FROM   SmenyCTE sub
        --          WHERE  sub.ZAM_ID = src.ZAM_ID
        --            AND  sub.Den    = src.Den
        --          ORDER BY sub.KodSmeny
        --          FOR XML PATH(N''), TYPE).value(N''.'',N''NVARCHAR(MAX)''),
        --         1, 1, N'') AS KodSmeny
    FROM  SmenyCTE
    -- src alias potřebný pro FOR XML PATH větev:
    -- FROM SmenyCTE src
    GROUP BY ZAM_ID, Pracoviste, RezimNazev, RezimSort, Zamestnanec, Den
)

-- ----------------------------------------------------------------
-- D) Finální SELECT s dynamickým PIVOTem přes dny v měsíci
-- ----------------------------------------------------------------
SELECT
      pvt.Pracoviste
    , pvt.RezimNazev                                     AS Rezim
    , pvt.Zamestnanec
    ' + @SelectCols + N'
    , CAST(ISNULL(f.PocetSmen, 0) AS NVARCHAR(10))
      + N''/''
      + CAST(CAST(ISNULL(f.CelkHodin, 0) AS DECIMAL(10,1)) AS NVARCHAR(15))
                                                         AS Fond
FROM
(
    SELECT Pracoviste, RezimNazev, RezimSort, ZAM_ID, Zamestnanec, Den, KodSmeny
    FROM   DenSmenyAgg
) src
PIVOT
(
    MAX(KodSmeny)
    FOR Den IN (' + @PivotCols + N')
) pvt
LEFT JOIN FondCTE f ON f.ZAM_ID = pvt.ZAM_ID
ORDER BY
      pvt.Pracoviste
    , pvt.RezimSort
    , pvt.Zamestnanec
;
';

-- ============================================================
-- 6. SPUŠTĚNÍ  (odkomentujte PRINT pro ladění)
-- ============================================================
-- PRINT @SQL;
EXEC sp_executesql @SQL;
