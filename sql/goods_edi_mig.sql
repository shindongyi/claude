/* ==========================================================================
   상품·GWP 물품신고 마이그 — 타겟 IFMA05M (상품 EDI 인터페이스)
   --------------------------------------------------------------------------
   대상
     ① 미신고   : MA9301C.EDI_RPT_YN = 'N' 인 상품·GWP          → EDI_RPT_CLS_CD '1' 신규
     ② 가격변동 : MA0045H 가격변경 이력이 있는데 신고 안 된 상품 → EDI_RPT_CLS_CD '3' 정정
                  (운영 배치 CUR_GOODS 커서 조건을 기간으로 넓힘)
                  ①에 이미 있는 상품은 ②에서 뺌 (신규로 현재가 신고)
     EDI 신고구분 (MA, MA087) : 1 신규 / 2 삭제 / 3 정정

   순서
     1) TEMP DDL  (TMP_IFMA05M = IFMA05M 구조 + 참고 컬럼)
     2) PL/SQL 적재 (INFC_ID 채번 포함)
     3) 검증
     4) 본테이블 IFMA05M 적재

   ※ 확인 필요 (값 정해지면 해당 줄만 수정)
     - INFC_ID 채번 규칙 (운영 배치가 쓰는 방식 / 함수)            → 2) 의 V_INFC_ID 줄
     - IFMA05M.GOOS_CD 에 상품코드? 세관상품코드(MA9301C.CSTM_GOOS_CD)? → 지금은 세관상품코드
     - EDI_DOC_STAT_CD 초기값 (전송 배치가 읽어 가는 값)           → 지금은 NULL
     - 단가 기준 점 / 일자 (FN_MA_GOOS_SDT_UCST 의 점코드·일자)    → 본점 '05', 12/1
     - 가격변동 조회 기간 / '신고 안 된 것' 판정 (IFMA05M 이력)
   ========================================================================== */


/* ==========================================================================
   1) TEMP DDL
   ========================================================================== */
CREATE TABLE TMP_IFMA05M AS
SELECT * FROM IFMA05M WHERE 1 = 0;

ALTER TABLE TMP_IFMA05M ADD
(
      MIG_GBN        VARCHAR2(10)          -- NEW 미신고 / CHG 가격변동
    , REF_GOOS_CD    VARCHAR2(20)          -- 원 상품코드
    , REF_GOOS_GWP   VARCHAR2(10)          -- 상품 / GWP
    , REF_ST_DT      VARCHAR2(8)           -- 가격변동 적용일 (CHG)
);


/* ==========================================================================
   2) PL/SQL 적재
   ========================================================================== */
DECLARE
    V_DRY_RUN     VARCHAR2(1)  := 'Y';            -- Y: 끝나고 ROLLBACK / N: 반영
    V_REGR_ID     VARCHAR2(10) := 'MIG';          -- 등록자 (확인)
    V_PGM_ID      VARCHAR2(50) := 'MIG_IFMA05M';  -- 등록프로그램ID
    V_STOR_CD     VARCHAR2(10) := '05';           -- 단가 기준 점 (확인)
    V_STD_DT      VARCHAR2(8)  := '20261201';     -- 단가 기준일 (오픈일)
    V_FROM_DT     VARCHAR2(8)  := '20260101';     -- 가격변동 조회 시작일 (확인)
    V_TO_DT       VARCHAR2(8)  := '20261201';     -- 가격변동 조회 종료일

    V_INFC_ID     VARCHAR2(20);
    V_CNT         NUMBER := 0;
    V_NEW_CNT     NUMBER := 0;
    V_CHG_CNT     NUMBER := 0;
    V_EXIST       NUMBER;
    V_CUR_GOOS    VARCHAR2(30);

    CURSOR C_SRC IS
    WITH
    -- ① 미신고 : MA9301C 신고 안 된 것
    NEW_T AS (
        SELECT 'NEW' AS MIG_GBN
             , '1' AS EDI_RPT_CLS_CD
             , R.COMP_CD
             , R.GOOS_CD
             , R.CSTM_GOOS_CD
             , R.CSTM_GOODS_TYPE_CD
             , '' AS ST_DT
          FROM MA9301C R
         WHERE R.COMP_CD = '01'
           AND R.USE_YN = 'Y'
           AND NVL(R.EDI_RPT_YN, 'N') = 'N'
    )
    ,
    -- ② 가격변동 : 운영 배치 CUR_GOODS 조건 + 기간
    CHG_GOOS AS (
        SELECT A.COMP_CD
             , A.GOOS_CD
             , MAX(A.ST_DT) AS ST_DT                                 -- 기간 내 마지막 변경일
          FROM MA0045H A                                             /* 점별상품가격변경이력 */
             , MA0040C B                                             /* 상품마스터 */
         WHERE A.COMP_CD = B.COMP_CD
           AND A.GOOS_CD = B.GOOS_CD
           AND A.COMP_CD = '01'
           AND NVL(A.REFL_YN, 'N') = 'Y'
           AND A.ST_DT BETWEEN V_FROM_DT AND V_TO_DT
           AND A.PRIC_CHG_RESN_CD IS NOT NULL
           AND B.HS_CD IS NOT NULL
           AND EXISTS (SELECT 1
                         FROM MA0045H X
                        WHERE X.COMP_CD = A.COMP_CD
                          AND X.STOR_CD = A.STOR_CD
                          AND X.GOOS_CD = A.GOOS_CD
                          AND X.END_DT = TO_CHAR(TO_DATE(A.ST_DT, 'YYYYMMDD') - 1, 'YYYYMMDD')
                          AND X.SALE_UCST_DOLR_AMT <> A.SALE_UCST_DOLR_AMT)
      --   AND A.STOR_CD = ''                                        /* 대상점 기준 */
         GROUP BY A.COMP_CD, A.GOOS_CD
    )
    ,
    CHG_T AS (
        SELECT 'CHG' AS MIG_GBN
             , '3' AS EDI_RPT_CLS_CD
             , R.COMP_CD
             , R.GOOS_CD
             , R.CSTM_GOOS_CD
             , R.CSTM_GOODS_TYPE_CD
             , C.ST_DT
          FROM CHG_GOOS C
          JOIN MA9301C R
            ON R.COMP_CD = C.COMP_CD
           AND R.GOOS_CD = C.GOOS_CD
           AND R.USE_YN = 'Y'
           AND R.EDI_RPT_YN = 'Y'                                    -- 신고된 코드의 가격 정정 (미신고는 ①)
         WHERE NOT EXISTS (SELECT 1                                  -- 변경일 이후 신고 이력 없는 것 ※ 판정 기준 확인
                             FROM IFMA05M I
                            WHERE I.COMP_CD = R.COMP_CD
                              AND I.GOOS_CD = R.CSTM_GOOS_CD
                              AND I.EDI_RPT_CLS_CD IN ('1', '3')
                              AND NVL(I.DEL_YN, 'N') = 'N'
                              AND I.CRT_DTTM >= TO_DATE(C.ST_DT, 'YYYYMMDD'))
    )
    ,
    TARG AS (
        SELECT * FROM NEW_T
        UNION ALL
        SELECT * FROM CHG_T
    )
    SELECT T.MIG_GBN
         , T.EDI_RPT_CLS_CD
         , T.COMP_CD
         , T.GOOS_CD
         , T.CSTM_GOOS_CD
         , T.CSTM_GOODS_TYPE_CD
         , T.ST_DT
         , CASE WHEN M.GOOS_CD IS NOT NULL THEN '상품'
                WHEN WM.GOOS_CD IS NOT NULL THEN 'GWP'
                ELSE '없음' END AS GOOS_GWP
           -- IFMA05M 항목
         , CASE WHEN M.GOOS_CD IS NOT NULL THEN M.GOOS_NM ELSE WM.GOOS_NM END AS GOOS_NM
         , CASE WHEN M.GOOS_CD IS NOT NULL THEN M.HS_CD ELSE WP.HS_CD END AS HS_CD
         , CASE WHEN M.GOOS_CD IS NOT NULL THEN US_OWNER.FN_IF_CSTM_STDZ_CONT(T.GOOS_CD)
                ELSE WP.STDZ_CONT END AS EDI_GOOS_STDZ_CONT
         , CASE WHEN M.GOOS_CD IS NOT NULL
                THEN NVL(US_OWNER.FN_MA_GOOS_SDT_UCST('01', V_STOR_CD, T.GOOS_CD, V_STD_DT, 'Y', 'SALE_UCST_DOLR_AMT'), 0)
                ELSE 0 END AS EDI_GOOS_UCST_AMT                      -- ※ GWP 단가 기준 확인
         , CASE WHEN M.GOOS_CD IS NOT NULL
                THEN BR.BRAN_NM || ' ' || M.REF_NO || ' ' || M.GOOS_NM
                ELSE WP.CSTM_GOOS_NM END AS CSTM_GOOS_NM
         , CASE WHEN M.GOOS_CD IS NOT NULL THEN V.GOOS_CAPA ELSE WP.GOOS_CAPA END AS GOOS_CAPA
         , T.CSTM_GOODS_TYPE_CD AS CSTM_ITEM_CLS_CD
         , CASE WHEN M.GOOS_CD IS NOT NULL THEN M.GOOS_TYPE_CD END AS GOOS_MANU_CLS_CD  -- ※ 제조구분 원천 확인
         , M.CSTM_GOOS_CTG_CD
         , CASE WHEN M.GOOS_CD IS NOT NULL THEN M.BRAN_CD ELSE WM.BRAN_CD END AS BRAN_CD
         , CASE WHEN M.GOOS_CD IS NOT NULL THEN BR.BRAN_NM ELSE WB.BRAN_NM END AS BRAN_NM
         , CASE WHEN M.GOOS_CD IS NULL THEN WP.SIZE_UNIT_CD
                WHEN M.CSTM_GOOS_CTG_CD IN ('02', '05') AND M.GOOS_LGRP_CD <> '390' THEN 'ML'
                WHEN M.CSTM_GOOS_CTG_CD = '02' AND M.GOOS_LGRP_CD = '390' THEN 'GR'
                WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD = '348' THEN 'ML'
                WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD <> '348' THEN 'U'
                ELSE ''
           END AS CAPA_UNIT_CD
         , WI.MNGE_LVL_CD
         , CASE WHEN M.GOOS_CD IS NOT NULL
                THEN US_OWNER.FN_MA_GOOS_SDT_UCST('01', V_STOR_CD, T.GOOS_CD, V_STD_DT, 'Y', 'SALE_UCST_WON_AMT')
                END AS SALE_UCST_WON_AMT                             -- ※ 원화 컬럼명 확인
         , CASE WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD <> '348' THEN 'U'
                ELSE 'EA' END AS QTY_UNIT_VAL                         -- ※ step2 QTY_UNIT_VAL 과 같게
      FROM TARG T
      LEFT JOIN MA0040C M
        ON M.COMP_CD = T.COMP_CD
       AND M.GOOS_CD = T.GOOS_CD
      LEFT JOIN MA0030C BR
        ON BR.COMP_CD = M.COMP_CD
       AND BR.BRAN_CD = M.BRAN_CD
      LEFT JOIN MA3118I V
        ON V.COMP_CD = T.COMP_CD
       AND V.GOOS_CD = T.GOOS_CD
      LEFT JOIN WM0310C WM
        ON WM.COMP_CD = T.COMP_CD
       AND WM.GOOS_CD = T.GOOS_CD
      LEFT JOIN MA0030C WB
        ON WB.COMP_CD = WM.COMP_CD
       AND WB.BRAN_CD = WM.BRAN_CD
      LEFT JOIN WM0314C WP
        ON WP.COMP_CD = T.COMP_CD
       AND WP.GOOS_CD = T.GOOS_CD
      LEFT JOIN WM0310I WI
        ON WI.COMP_CD = T.COMP_CD
       AND WI.GOOS_CD = T.GOOS_CD
     ORDER BY T.MIG_GBN DESC, T.CSTM_GOOS_CD;                        -- NEW 먼저, CHG 나중

BEGIN
    DBMS_OUTPUT.ENABLE(NULL);

    SELECT COUNT(*) INTO V_EXIST FROM TMP_IFMA05M;
    IF V_EXIST > 0 THEN
        RAISE_APPLICATION_ERROR(-20001, 'TMP_IFMA05M 에 이미 데이터 있음 → DELETE 후 실행');
    END IF;

    FOR R IN C_SRC LOOP
        V_CUR_GOOS := R.GOOS_CD;
        V_CNT      := V_CNT + 1;

        -- ★ INFC_ID 채번 : 운영 규칙 확인 후 이 줄만 교체 (20자리)
        V_INFC_ID := 'MIG' || TO_CHAR(SYSDATE, 'YYMMDDHH24MI') || LPAD(V_CNT, 7, '0');

        INSERT INTO TMP_IFMA05M
        (
              COMP_CD, INFC_ID, GOOS_CD, GOOS_NM, HS_CD
            , EDI_GOOS_STDZ_CONT, EDI_GOOS_UCST_AMT, EDI_RPT_CLS_CD, EDI_DOC_STAT_CD, CRT_DTTM
            , REG_PGM_ID, FIRS_REGR_ID, FIRS_REG_DTTM, FINA_REGR_ID, FINA_REG_DTTM
            , CSTM_GOOS_NM, DEL_YN, GOOS_BOTL_CNT, GOOS_CAPA, CSTM_RPT_NO
            , CSTM_ITEM_CLS_CD, GOOS_MANU_CLS_CD, CSTM_GOOS_CTG_CD, BRAN_CD, BRAN_NM
            , CAPA_UNIT_CD, MNGE_LVL_CD, SALE_UCST_WON_AMT, USE_YN, QTY_UNIT_VAL
            , MIG_GBN, REF_GOOS_CD, REF_GOOS_GWP, REF_ST_DT
        )
        VALUES
        (
              R.COMP_CD, V_INFC_ID, R.CSTM_GOOS_CD, R.GOOS_NM, R.HS_CD                -- ※ GOOS_CD = 세관상품코드
            , R.EDI_GOOS_STDZ_CONT, R.EDI_GOOS_UCST_AMT, R.EDI_RPT_CLS_CD, NULL, SYSDATE   -- ※ EDI_DOC_STAT_CD 초기값
            , V_PGM_ID, V_REGR_ID, SYSDATE, V_REGR_ID, SYSDATE
            , R.CSTM_GOOS_NM, 'N', NULL, R.GOOS_CAPA, NULL
            , R.CSTM_ITEM_CLS_CD, R.GOOS_MANU_CLS_CD, R.CSTM_GOOS_CTG_CD, R.BRAN_CD, R.BRAN_NM
            , R.CAPA_UNIT_CD, R.MNGE_LVL_CD, R.SALE_UCST_WON_AMT, 'Y', R.QTY_UNIT_VAL
            , R.MIG_GBN, R.GOOS_CD, R.GOOS_GWP, R.ST_DT
        );

        IF R.MIG_GBN = 'NEW' THEN
            V_NEW_CNT := V_NEW_CNT + 1;
        ELSE
            V_CHG_CNT := V_CHG_CNT + 1;
        END IF;
    END LOOP;

    DBMS_OUTPUT.PUT_LINE('IFMA05M 마이그 SUCCESS');
    DBMS_OUTPUT.PUT_LINE('신규(미신고)   = ' || V_NEW_CNT);
    DBMS_OUTPUT.PUT_LINE('정정(가격변동) = ' || V_CHG_CNT);

    IF V_DRY_RUN = 'Y' THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('DRY RUN → ROLLBACK');
    ELSE
        DBMS_OUTPUT.PUT_LINE('반영됨 → 건수 확인 후 COMMIT');
    END IF;

EXCEPTION
    WHEN OTHERS THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('FAIL 상품 : ' || V_CUR_GOOS);
        DBMS_OUTPUT.PUT_LINE(SQLERRM);
        RAISE;
END;
/

/* 다시 돌릴 때
DELETE FROM TMP_IFMA05M;
COMMIT;
*/


/* ==========================================================================
   3) 검증
   ========================================================================== */
-- 3-1. 구분별 건수
SELECT MIG_GBN
     , REF_GOOS_GWP
     , CSTM_ITEM_CLS_CD
     , COUNT(*) AS CNT
  FROM TMP_IFMA05M
 GROUP BY MIG_GBN, REF_GOOS_GWP, CSTM_ITEM_CLS_CD
 ORDER BY 1, 2, 3;

-- 3-2. 마스터 못 찾은 것 / 필수값 누락
SELECT SUM(CASE WHEN REF_GOOS_GWP = '없음'          THEN 1 ELSE 0 END) AS NO_MASTER
     , SUM(CASE WHEN GOOS_CD IS NULL                THEN 1 ELSE 0 END) AS NO_GOOS_CD
     , SUM(CASE WHEN HS_CD IS NULL                  THEN 1 ELSE 0 END) AS NO_HS_CD
     , SUM(CASE WHEN GOOS_NM IS NULL                THEN 1 ELSE 0 END) AS NO_GOOS_NM
     , SUM(CASE WHEN NVL(EDI_GOOS_UCST_AMT, 0) = 0  THEN 1 ELSE 0 END) AS ZERO_UCST
     , SUM(CASE WHEN EDI_GOOS_STDZ_CONT IS NULL     THEN 1 ELSE 0 END) AS NO_STDZ
     , COUNT(*)                                                        AS TOTAL
  FROM TMP_IFMA05M;

-- 3-3. 같은 세관상품코드 중복 (신규·정정 겹침 등)
SELECT GOOS_CD
     , COUNT(*) AS CNT
     , LISTAGG(MIG_GBN, ',') WITHIN GROUP (ORDER BY MIG_GBN) AS GBN
  FROM TMP_IFMA05M
 GROUP BY GOOS_CD
HAVING COUNT(*) > 1;

-- 3-4. 정정 건 : 직전가 → 현재가 (샘플 검토)
SELECT T.GOOS_CD
     , T.REF_GOOS_CD
     , T.REF_ST_DT
     , T.EDI_GOOS_UCST_AMT
  FROM TMP_IFMA05M T
 WHERE T.MIG_GBN = 'CHG'
   AND ROWNUM <= 100;


/* ==========================================================================
   4) 본테이블 적재
   ========================================================================== */
INSERT INTO IFMA05M
(
      COMP_CD, INFC_ID, GOOS_CD, GOOS_NM, HS_CD
    , EDI_GOOS_STDZ_CONT, EDI_GOOS_UCST_AMT, EDI_RPT_CLS_CD, EDI_DOC_STAT_CD, CRT_DTTM
    , REG_PGM_ID, FIRS_REGR_ID, FIRS_REG_DTTM, FINA_REGR_ID, FINA_REG_DTTM
    , CSTM_GOOS_NM, DEL_YN, GOOS_BOTL_CNT, GOOS_CAPA, CSTM_RPT_NO
    , CSTM_ITEM_CLS_CD, GOOS_MANU_CLS_CD, CSTM_GOOS_CTG_CD, BRAN_CD, BRAN_NM
    , CAPA_UNIT_CD, MNGE_LVL_CD, SALE_UCST_WON_AMT, USE_YN, QTY_UNIT_VAL
)
SELECT COMP_CD, INFC_ID, GOOS_CD, GOOS_NM, HS_CD
     , EDI_GOOS_STDZ_CONT, EDI_GOOS_UCST_AMT, EDI_RPT_CLS_CD, EDI_DOC_STAT_CD, SYSDATE
     , REG_PGM_ID, FIRS_REGR_ID, SYSDATE, FINA_REGR_ID, SYSDATE
     , CSTM_GOOS_NM, DEL_YN, GOOS_BOTL_CNT, GOOS_CAPA, CSTM_RPT_NO
     , CSTM_ITEM_CLS_CD, GOOS_MANU_CLS_CD, CSTM_GOOS_CTG_CD, BRAN_CD, BRAN_NM
     , CAPA_UNIT_CD, MNGE_LVL_CD, SALE_UCST_WON_AMT, USE_YN, QTY_UNIT_VAL
  FROM TMP_IFMA05M
 WHERE REF_GOOS_GWP <> '없음'                                         -- 마스터 없는 건 제외 (3-2 확인)
 ORDER BY MIG_GBN DESC, INFC_ID;

-- 건수 확인 후 COMMIT
-- ※ IFMA05M 적재 후 MA9301C.EDI_RPT_YN 을 바꿀지는 운영 배치(결과 수신) 쪽 처리 확인
