/* ==========================================================================
   상품·GWP 물품신고 마이그 (12/8 오픈) — 타겟 IFMA05M (상품 EDI 인터페이스)
   --------------------------------------------------------------------------
   참고 : 12/1 관세 자료 제출 스크립트 [AMDF-51588]
          PP_181783_GWANSE_EXPORT_TMP_261201 → PP_181783_GWANSE_EXPORT_261201
          → 항목 변환·제외 조건을 그대로 가져오고, 결과를 IFMA05M 으로 넣음

   대상
     ① 미신고   : 세관상품코드가 MA9301C 에 신고(EDI_RPT_YN='Y') 안 된 것          → EDI_RPT_CLS_CD '1' 신규
     ② 가격변동 : 신고된 상품 중 12/2~12/8 가격변경(MA0045H, 운영 CUR_GOODS 조건) → EDI_RPT_CLS_CD '3' 정정
                  GWP 는 가격 0 → 신규만
     12/1 하드코딩 제외 상품(NOT IN 14건)은 뺌. 삭제 HS 테이블(PP_181783_GWANSE_DEL_HSCD_261201) 제외는 유지
     EDI 신고구분 (MA, MA087) : 1 신규 / 2 삭제 / 3 정정

   순서
     1) TT_GOODS_EDI_TMP_261208 : 상품 기본 (12/1 TMP 쿼리와 동일, 일자만 12/8 고정)
     2) TT_GOODS_EDI_261208     : 신고 항목 변환 + 제외 조건 + 신규/정정 판정
     3) TMP_IFMA05M DDL
     4) PL/SQL 적재 (INFC_ID 채번)
     5) 검증
     6) 본테이블 IFMA05M 적재

   ※ 확인 필요
     - INFC_ID 채번 규칙                         → 4) V_INFC_ID 줄
     - EDI_DOC_STAT_CD 초기값                    → 지금 NULL
     - 12/1 제출분(PP_181783_GWANSE_EXPORT_261201)을 "신고됨"으로 볼지 → 2) NEW 판정
     - GWP : 12/1 스크립트에 없어서 항목은 GWP 마스터 기준 (세관상품코드·제조구분·상품종류코드 확인)
     - 날짜 '20261208' 은 리터럴. 오픈일 바뀌면 전체 바꾸기
   ========================================================================== */


/* ==========================================================================
   1) 상품 기본 — 12/1 TMP 쿼리 그대로 (SYSDATE → '20261208')
      MA0042L 바코드(02) 유효, 본점·T1·T2 계약 브랜드, 점별상품, 12/8 USD 환율
   ========================================================================== */
-- DROP TABLE TT_GOODS_EDI_TMP_261208 PURGE;
CREATE TABLE TT_GOODS_EDI_TMP_261208 AS
SELECT ROWNUM RNUM, T.*
  FROM (
        SELECT DISTINCT A.COMP_CD
             , A.GOOS_TYPE_CD
             , A.GOOS_CD
             , SUBSTR(B.AGIG_CD, 6, 1) AGIG_CD
             , A.BRAN_CD
             , C.BRAN_NM
             , A.REF_NO
             , A.GOOS_NM
             , A.HS_CD
             , C.ENTE_SCAL_CLS_CD
             , A.UNIT_OBTE_QTY
             , A.GOOS_LGRP_CD
             , NVL(D.GOOS_CAPA, 0) GOOS_CAPA
             , NVL(D.GOOS_BOTL_CNT, 0) GOOS_BOTL_CNT
             , A.CSTM_GOOS_CD
             , A.CSTM_GOOS_CTG_CD
             , FN_MA_GOOS_SDT_UCST(A.COMP_CD, MIN(F.STOR_CD), A.GOOS_CD, '20261208', 'Y', 'SALE_UCST_DOLR_AMT') AS EDI_GOOS_UCOS_AMT
             , TRUNC(NVL(FN_MA_GOOS_SDT_UCST(A.COMP_CD, MIN(F.STOR_CD), A.GOOS_CD, '20261208', 'Y', 'SALE_UCST_DOLR_AMT'), 0) * G.TRD_STD_EXCH_RTE) AS SALE_UCST_WON_AMT   /*판매단가원화금액*/
          FROM MA0040C A
             , MA0042L B
             , MA0030C C
             , MA3118I D
             , MA0031L E
             , MA0044I F
             , MA0140I G
         WHERE A.COMP_CD = B.COMP_CD
           AND A.GOOS_CD = B.GOOS_CD
           AND A.COMP_CD = C.COMP_CD
           AND A.BRAN_CD = C.BRAN_CD
           AND A.COMP_CD = D.COMP_CD(+)
           AND A.GOOS_CD = D.GOOS_CD(+)
           AND C.COMP_CD = E.COMP_CD(+)
           AND C.BRAN_CD = E.BRAN_CD(+)
           AND A.COMP_CD = F.COMP_CD
           AND A.GOOS_CD = F.GOOS_CD
           AND E.STOR_CD = F.STOR_CD
           AND B.BRCD_CLS_CD = '02'
           AND '20261208' BETWEEN B.ST_DT AND B.END_DT
           AND NVL(E.STOR_CD(+), '05') IN ('05', '15', '17')
           AND '20261208' BETWEEN NVL(E.CNTR_ST_DT(+), '20261208') AND NVL(E.CNTR_END_DT, '20261208')
           AND NVL(E.USE_YN(+), 'Y') = 'Y'
           AND F.COMP_CD = G.COMP_CD
           AND G.CUR_CD = 'USD'
           AND G.EXCH_RTE_NOTI_CD = '01'
           AND G.SALE_STD_DT = '20261208'                                 -- 전일에 무조건 생성
           AND A.CSTM_GOOS_CTG_CD != '15'
           AND NOT EXISTS (SELECT 1
                             FROM PP_181783_GWANSE_EXPORT_2 TT
                            WHERE SUBSTR(A.GOOS_CD, 2, 11) = SUBSTR(TT.GOOS_CD, 2, 11))
         GROUP BY A.COMP_CD
                , A.GOOS_TYPE_CD
                , A.GOOS_CD
                , B.AGIG_CD
                , A.BRAN_CD
                , C.BRAN_NM
                , A.REF_NO
                , A.GOOS_NM
                , A.HS_CD
                , C.ENTE_SCAL_CLS_CD
                , A.UNIT_OBTE_QTY
                , A.GOOS_LGRP_CD
                , D.GOOS_CAPA
                , D.GOOS_BOTL_CNT
                , A.CSTM_GOOS_CD
                , A.CSTM_GOOS_CTG_CD
                , G.TRD_STD_EXCH_RTE
       ) T
;


/* ==========================================================================
   2) 신고 항목 변환 + 제외 조건 + 신규/정정 판정
      항목 변환·제외 조건 = 12/1 INSERT 쿼리 그대로
      MIG_GBN : NEW 신규 / CHG 정정 / SKIP 대상 아님 (신고됐고 가격변동 없음)
   ========================================================================== */
-- DROP TABLE TT_GOODS_EDI_261208 PURGE;
CREATE TABLE TT_GOODS_EDI_261208 AS
SELECT X.*
     , CASE WHEN X.RPT_YN = 'N' THEN 'NEW'
            WHEN X.GOOS_GWP = '상품' AND X.CHG_ST_DT IS NOT NULL THEN 'CHG'
            ELSE 'SKIP' END AS MIG_GBN
  FROM (
        SELECT V.*
               -- 신고 여부 : 세관상품코드가 MA9301C 에 신고된 게 있으면 Y
             , CASE WHEN EXISTS (SELECT 1
                                   FROM MA9301C R
                                  WHERE R.COMP_CD = V.COMP_CD
                                    AND R.CSTM_GOOS_CD = V.CSTM_GOOS_CD_NEW
                                    AND R.USE_YN = 'Y'
                                    AND R.EDI_RPT_YN = 'Y')
                    THEN 'Y'
                    -- ※ 12/1 관세 제출분도 신고된 것으로 볼 때 아래 주석 해제
                 -- WHEN EXISTS (SELECT 1
                 --                FROM PP_181783_GWANSE_EXPORT_261201 P
                 --               WHERE P.GOOS_CD = V.CSTM_GOOS_CD_NEW)
                 -- THEN 'Y'
                    ELSE 'N' END AS RPT_YN
               -- 가격변동 : 12/2~12/8 변경 (운영 CUR_GOODS 조건)
             , (SELECT MAX(H.ST_DT)
                  FROM MA0045H H                                          /* 점별상품가격변경이력 */
                 WHERE H.COMP_CD = V.COMP_CD
                   AND H.GOOS_CD = V.GOOS_CD
                   AND NVL(H.REFL_YN, 'N') = 'Y'
                   AND H.ST_DT BETWEEN '20261202' AND '20261208'
                   AND H.PRIC_CHG_RESN_CD IS NOT NULL
                   AND EXISTS (SELECT 1
                                 FROM MA0045H P
                                WHERE P.COMP_CD = H.COMP_CD
                                  AND P.STOR_CD = H.STOR_CD
                                  AND P.GOOS_CD = H.GOOS_CD
                                  AND P.END_DT = TO_CHAR(TO_DATE(H.ST_DT, 'YYYYMMDD') - 1, 'YYYYMMDD')
                                  AND P.SALE_UCST_DOLR_AMT <> H.SALE_UCST_DOLR_AMT)) AS CHG_ST_DT
          FROM (
                -- ■ 상품
                SELECT '상품' AS GOOS_GWP
                     , TOT.COMP_CD
                     , TOT.GOOS_CD
                     , 'PD' AS GUYU_CD                                                -- 면세점고유코드
                     , CASE WHEN TOT.AGIG_CD = 1 THEN DECODE(TOT.GOOS_TYPE_CD, '1', 5, 6) || SUBSTR(TOT.GOOS_CD, 2, 11)
                            ELSE TOT.GOOS_CD
                       END AS CSTM_GOOS_CD_NEW                                        -- 상품코드 (to-be 세관상품코드)
                     , SUBSTRB(   TRIM(FN_MA_BRAN_NM(TOT.COMP_CD, TOT.BRAN_CD))
                               || ' ' || TRIM(REGEXP_REPLACE(REPLACE(TOT.REF_NO, '''', '`'), FN_MA_PATTERN(TOT.COMP_CD, 'REF_NO'), ' '))
                               || ' ' || TRIM(REGEXP_REPLACE(REPLACE(TOT.GOOS_NM, '''', '`'), FN_MA_PATTERN(TOT.COMP_CD, 'GOOS_NM'), ' '))
                             , 0, 200) AS ITEM_NM                                     -- 품명
                     , SUBSTRB(TOT.REF_NO, 0, 50) AS STDZ_CONT                       -- 규격
                     , TOT.SALE_UCST_WON_AMT                                          -- 단가(원화)
                     , TOT.EDI_GOOS_UCOS_AMT                                          -- 단가(미화)
                     , TOT.HS_CD                                                      -- HS부호
                     , CASE WHEN TOT.AGIG_CD = 1 THEN 'W'
                            WHEN TOT.GOOS_TYPE_CD = 1 THEN 'T'
                            ELSE 'D' END AS ITEM_CLS                                  -- 물품구분
                     , CASE WHEN TOT.GOOS_TYPE_CD = '2' AND TOT.ENTE_SCAL_CLS_CD = '01' THEN 'C'
                            WHEN TOT.GOOS_TYPE_CD = '2' AND TOT.ENTE_SCAL_CLS_CD != '01' THEN 'D'
                            ELSE 'B'
                       END AS MANU_CLS                                                -- 제조구분
                     , TOT.CSTM_GOOS_CTG_CD || '99' AS GOOS_CTG                       -- 상품종류코드
                     , TOT.BRAN_CD                                                    -- 브랜드코드
                     , SUBSTRB(TOT.BRAN_NM, 0, 200) AS BRAN_NM                        -- 브랜드명
                     , CASE WHEN TOT.CSTM_GOOS_CTG_CD = '06' AND TOT.GOOS_LGRP_CD <> '348' THEN '갑'   /* 액상담배를 제외한 나머지 담배 */
                            ELSE 'EA'                                                                   /* 수량단위값 */
                       END AS QTY_UNIT                                                -- 수량단위
                     , CASE WHEN (TOT.HS_CD = '3303001000' OR TOT.CSTM_GOOS_CTG_CD IN ('02', '05')) AND TOT.GOOS_LGRP_CD != '390' THEN 'ML'   /* 고체향수 제외한 향수/주류 */
                            WHEN (TOT.HS_CD = '3303001000' OR TOT.CSTM_GOOS_CTG_CD = '02') AND TOT.GOOS_LGRP_CD = '390' THEN 'GR'           /* 고체 향수 */
                            WHEN TOT.CSTM_GOOS_CTG_CD = '06' AND TOT.GOOS_LGRP_CD = '348' THEN 'ML'                                         /* 담배중 액상 */
                            WHEN TOT.CSTM_GOOS_CTG_CD = '06' AND TOT.GOOS_LGRP_CD != '348' THEN 'U'                                         /* 액상담배를 제외한 나머지 담배 */
                            ELSE ''
                       END AS CAPA_UNIT                                               -- 용량단위
                     , CASE WHEN TOT.CSTM_GOOS_CTG_CD IN ('02', '05', '06') THEN TO_NUMBER(TOT.GOOS_CAPA)
                            WHEN (TOT.HS_CD LIKE '2203%' OR TOT.HS_CD LIKE '2204%' OR TOT.HS_CD LIKE '2205%' OR TOT.HS_CD LIKE '2206%' OR TOT.HS_CD LIKE '2208%' OR TOT.HS_CD = '3303001000') THEN TO_NUMBER(TOT.GOOS_CAPA)
                            ELSE NULL
                       END AS CAPA                                                    -- 용량
                     , DECODE(TOT.CSTM_GOOS_CTG_CD, '05', NVL(TOT.GOOS_BOTL_CNT, 1), NULL) AS BOTL_CNT   -- 개수 (주류 미기재 건은 1)
                     , CAST(NULL AS VARCHAR2(10)) AS GWP_GRADE                        -- GWP물품등급 (CTAS 라 타입 지정)
                     , 'Y' AS USE_YN                                                  -- 사용여부
                     , CASE WHEN LENGTH(TOT.CSTM_GOOS_CD) < 12 THEN TOT.CSTM_GOOS_CD
                            WHEN TOT.AGIG_CD = 1 THEN TOT.CSTM_GOOS_CD
                            ELSE ''
                       END AS BEF_CSTM_GOOS_CD                                        -- 이전상품코드 (to-be 세관상품코드)
                  FROM (SELECT A.*
                          FROM TT_GOODS_EDI_TMP_261208 A
                         WHERE A.HS_CD IS NOT NULL
                           -- 담배, 향수, 주류의 경우 용량이 0초과 건만 추출
                           AND (CASE WHEN A.CSTM_GOOS_CTG_CD IN ('02', '05', '06') AND NVL(A.GOOS_CAPA, 0) < 1 THEN 0
                                     ELSE 1
                                END) = 1
                           -- 주류, 향수 HS코드의 경우 용량이나 용량단위 없으면 제외
                           AND CASE WHEN (A.HS_CD LIKE '2203%' OR A.HS_CD LIKE '2204%' OR A.HS_CD LIKE '2205%' OR A.HS_CD LIKE '2206%' OR A.HS_CD LIKE '2208%' OR A.HS_CD = '3303001000')
                                         AND (A.GOOS_CAPA IS NULL OR A.GOOS_CAPA = 0) THEN 0
                                    ELSE 1 END = 1
                           AND (CASE WHEN A.HS_CD = '3303001000' AND A.CSTM_GOOS_CTG_CD != '02' THEN 0
                                     ELSE 1 END) = 1
                           AND A.EDI_GOOS_UCOS_AMT > 0                                -- 단가 0인 경우 제외
                           -- 삭제된 HS코드 (12/1 제외 처리된 테이블 그대로)
                           AND NOT EXISTS (SELECT 1
                                             FROM PP_181783_GWANSE_DEL_HSCD_261201 T
                                            WHERE (CASE WHEN A.AGIG_CD = 1 THEN DECODE(A.GOOS_TYPE_CD, '1', 5, 6) || SUBSTR(A.GOOS_CD, 2, 11)
                                                        ELSE A.GOOS_CD
                                                   END) = T.GOOS_CD)
                       ) TOT
                UNION ALL
                -- ■ GWP (가격 0 → 신규만, 가격변동 없음)
                SELECT 'GWP' AS GOOS_GWP
                     , WM.COMP_CD
                     , WM.GOOS_CD
                     , 'PD' AS GUYU_CD
                     , NVL((SELECT MAX(R.CSTM_GOOS_CD)
                              FROM MA9301C R
                             WHERE R.COMP_CD = WM.COMP_CD
                               AND R.GOOS_CD = WM.GOOS_CD
                               AND R.USE_YN = 'Y'), WM.GOOS_CD) AS CSTM_GOOS_CD_NEW  -- ※ GWP 세관상품코드 규칙 확인
                     , SUBSTRB(   TRIM(FN_MA_BRAN_NM(WM.COMP_CD, WM.BRAN_CD))
                               || ' ' || TRIM(REGEXP_REPLACE(REPLACE(NVL(WP.CSTM_GOOS_NM, WM.GOOS_NM), '''', '`'), FN_MA_PATTERN(WM.COMP_CD, 'GOOS_NM'), ' '))
                             , 0, 200) AS ITEM_NM                                     -- 품명
                     , SUBSTRB(WP.STDZ_CONT, 0, 50) AS STDZ_CONT                     -- 규격
                     , 0 AS SALE_UCST_WON_AMT                                         -- 단가(원화)
                     , 0 AS EDI_GOOS_UCOS_AMT                                         -- 단가(미화)
                     , WP.HS_CD
                     , 'D' AS ITEM_CLS                                                -- 물품구분 (GWP = D)
                     , 'B' AS MANU_CLS                                                -- 제조구분 ※ 확인
                     , NULL AS GOOS_CTG                                               -- 상품종류코드 ※ 확인
                     , WM.BRAN_CD
                     , SUBSTRB(WB.BRAN_NM, 0, 200) AS BRAN_NM
                     , 'EA' AS QTY_UNIT
                     , WP.SIZE_UNIT_CD AS CAPA_UNIT
                     , TO_NUMBER(WP.GOOS_CAPA) AS CAPA
                     , NULL AS BOTL_CNT
                     , WI.MNGE_LVL_CD AS GWP_GRADE                                    -- GWP물품등급
                     , 'Y' AS USE_YN
                     , NULL AS BEF_CSTM_GOOS_CD
                  FROM WM0310C WM                                                     /* GWP 마스터 */
                     , WM0314C WP
                     , WM0310I WI
                     , MA0030C WB
                 WHERE WM.COMP_CD = '01'
                   AND WM.COMP_CD = WP.COMP_CD(+)
                   AND WM.GOOS_CD = WP.GOOS_CD(+)
                   AND WM.COMP_CD = WI.COMP_CD(+)
                   AND WM.GOOS_CD = WI.GOOS_CD(+)
                   AND WM.COMP_CD = WB.COMP_CD(+)
                   AND WM.BRAN_CD = WB.BRAN_CD(+)
                   AND WP.HS_CD IS NOT NULL
               ) V
       ) X
;

-- 판정 건수 확인
SELECT GOOS_GWP
     , MIG_GBN
     , ITEM_CLS
     , COUNT(*) AS CNT
  FROM TT_GOODS_EDI_261208
 GROUP BY GOOS_GWP, MIG_GBN, ITEM_CLS
 ORDER BY 1, 2;


/* ==========================================================================
   3) TEMP DDL — IFMA05M 구조 + 참고 컬럼
   ========================================================================== */
-- DROP TABLE TMP_IFMA05M PURGE;
CREATE TABLE TMP_IFMA05M AS
SELECT * FROM IFMA05M WHERE 1 = 0;

ALTER TABLE TMP_IFMA05M ADD
(
      MIG_GBN            VARCHAR2(10)      -- NEW 신규 / CHG 정정
    , REF_GOOS_CD        VARCHAR2(20)      -- 원 상품코드
    , REF_BEF_CSTM_CD    VARCHAR2(24)      -- 이전상품코드
    , REF_CHG_ST_DT      VARCHAR2(8)       -- 가격변동 적용일
    , REF_ITEM_NM        VARCHAR2(200)     -- 품명 원본 (자르기 전)
    , REF_GOOS_GWP       VARCHAR2(10)      -- 상품 / GWP
);


/* ==========================================================================
   4) PL/SQL 적재 — TT_GOODS_EDI_261208 의 NEW / CHG
   ========================================================================== */
DECLARE
    V_DRY_RUN     VARCHAR2(1)  := 'Y';            -- Y: 끝나고 ROLLBACK / N: 반영
    V_REGR_ID     VARCHAR2(10) := 'MIG';          -- 등록자 (확인)
    V_PGM_ID      VARCHAR2(50) := 'MIG_IFMA05M';  -- 등록프로그램ID

    V_INFC_ID     VARCHAR2(20);
    V_CNT         NUMBER := 0;
    V_NEW_CNT     NUMBER := 0;
    V_CHG_CNT     NUMBER := 0;
    V_EXIST       NUMBER;
    V_CUR_GOOS    VARCHAR2(30);

    CURSOR C_SRC IS
    SELECT T.*
      FROM TT_GOODS_EDI_261208 T
     WHERE T.MIG_GBN IN ('NEW', 'CHG')
     ORDER BY T.MIG_GBN DESC, T.CSTM_GOOS_CD_NEW;                     -- NEW 먼저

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
            , MIG_GBN, REF_GOOS_CD, REF_BEF_CSTM_CD, REF_CHG_ST_DT, REF_ITEM_NM, REF_GOOS_GWP
        )
        VALUES
        (
              R.COMP_CD, V_INFC_ID, R.CSTM_GOOS_CD_NEW, SUBSTRB(R.ITEM_NM, 1, 100), R.HS_CD     -- 상품코드 = to-be 세관상품코드
            , R.STDZ_CONT, R.EDI_GOOS_UCOS_AMT, DECODE(R.MIG_GBN, 'NEW', '1', '3'), NULL, SYSDATE   -- ※ EDI_DOC_STAT_CD 초기값
            , V_PGM_ID, V_REGR_ID, SYSDATE, V_REGR_ID, SYSDATE
            , SUBSTRB(R.ITEM_NM, 1, 150), 'N', R.BOTL_CNT, R.CAPA, NULL
            , R.ITEM_CLS, R.MANU_CLS, R.GOOS_CTG, R.BRAN_CD, SUBSTRB(R.BRAN_NM, 1, 50)
            , R.CAPA_UNIT, R.GWP_GRADE, R.SALE_UCST_WON_AMT, R.USE_YN, R.QTY_UNIT
            , R.MIG_GBN, R.GOOS_CD, R.BEF_CSTM_GOOS_CD, R.CHG_ST_DT, R.ITEM_NM, R.GOOS_GWP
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
   5) 검증
   ========================================================================== */
-- 5-1. 구분별 건수
SELECT REF_GOOS_GWP
     , MIG_GBN
     , CSTM_ITEM_CLS_CD
     , EDI_RPT_CLS_CD
     , COUNT(*) AS CNT
  FROM TMP_IFMA05M
 GROUP BY REF_GOOS_GWP, MIG_GBN, CSTM_ITEM_CLS_CD, EDI_RPT_CLS_CD
 ORDER BY 1, 2;

-- 5-2. 같은 세관상품코드 중복 (0 이어야 함)
SELECT GOOS_CD
     , COUNT(*) AS CNT
  FROM TMP_IFMA05M
 GROUP BY GOOS_CD
HAVING COUNT(*) > 1;

-- 5-3. 길이 때문에 잘린 품명 (GOOS_NM 100 / CSTM_GOOS_NM 150 Byte)
SELECT GOOS_CD
     , LENGTHB(REF_ITEM_NM) AS LEN
     , REF_ITEM_NM
  FROM TMP_IFMA05M
 WHERE LENGTHB(REF_ITEM_NM) > 100;

-- 5-4. 필수값
SELECT SUM(CASE WHEN HS_CD IS NULL               THEN 1 ELSE 0 END) AS NO_HS_CD
     , SUM(CASE WHEN REF_GOOS_GWP = '상품' AND NVL(EDI_GOOS_UCST_AMT, 0) = 0 THEN 1 ELSE 0 END) AS ZERO_UCST
     , SUM(CASE WHEN SALE_UCST_WON_AMT IS NULL   THEN 1 ELSE 0 END) AS NO_WON
     , SUM(CASE WHEN CSTM_ITEM_CLS_CD IS NULL    THEN 1 ELSE 0 END) AS NO_ITEM_CLS
     , COUNT(*)                                                     AS TOTAL
  FROM TMP_IFMA05M;

-- 5-5. 12/1 제출분과 겹치는 신규 (겹치면 "신고됨" 기준 다시 확인)
SELECT T.GOOS_CD
     , T.MIG_GBN
  FROM TMP_IFMA05M T
 WHERE T.MIG_GBN = 'NEW'
   AND EXISTS (SELECT 1
                 FROM PP_181783_GWANSE_EXPORT_261201 P
                WHERE P.GOOS_CD = T.GOOS_CD);


/* ==========================================================================
   6) 본테이블 적재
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
 ORDER BY MIG_GBN DESC, INFC_ID;

-- 건수 확인 후 COMMIT
-- ※ 적재 후 MA9301C.EDI_RPT_YN 갱신은 운영 배치(결과 수신) 쪽 처리 확인
