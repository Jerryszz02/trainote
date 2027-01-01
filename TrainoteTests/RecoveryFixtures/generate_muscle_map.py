"""Audit the frozen catalog against reviewed movement families. Use --write to regenerate.

No automatic assignment by target, equipment or tracking mode. IDs are assigned once,
including near-duplicates, so a catalog revision needs an explicit engineering review.
Keep the v0.1 control for reproducible replay. Neither map is an EMG measurement.
"""
import argparse
import hashlib
import json
import re
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RESOURCES = ROOT / 'Trainote/Resources'
CATALOG = RESOURCES / 'ExerciseCatalog.json'
MODES = RESOURCES / 'ExerciseTrackingModes.json'
OUTPUT = RESOURCES / 'ExerciseMuscleMap.json'

assignments = {}


def assign(ids, primary, secondary='', kind='resistance'):
    regions = primary.split() + secondary.split()
    assert primary.split() and len(regions) == len(set(regions)), (ids, regions)
    for key in ids.split():
        assert key not in assignments, f'{key} assigned more than once'
        assignments[key] = dict(status='mapped', loadType=kind,
                                primaryRegions=primary.split(), secondaryRegions=secondary.split())


# Mobility and stretching. Roles describe participation only.
def stretch(ids, primary, secondary=''):
    assign(ids, primary, secondary, 'stretch')


stretch('1512 1713 1714 0613', 'quads', 'hipFlexors')
stretch('1708 1407 1377 1378 1390 1398', 'gastrocnemius soleus')
stretch('1709 1710 2205 1424 2567', 'gluteusMaximus hipAbductors')
stretch('1716 1405 1259 1271 1272 1167', 'pectorals', 'anteriorDeltoid')
stretch('1712 1494 2571', 'adductors')
stretch('1548 1560 1511 1576 1582 1599', 'hamstrings', 'gastrocnemius')
stretch('1559 2202 3642', 'hipFlexors', 'quads')
stretch('1338 1341 2208 0690 1363', 'spinalErectors', 'upperBack')
stretch('1339 1342 1346 2207 1358 0794', 'lats', 'obliques')
stretch('1745 0643 0817', 'triceps')
stretch('1564', 'hipFlexors quads')
stretch('1419', 'obliques', 'spinalErectors')
stretch('1403 0716', 'neck', 'traps')
stretch('1388 1389', 'lowerLeg', 'soleus')
stretch('0669', 'posteriorDeltoid', 'upperBack')
stretch('1585', 'hipFlexors gastrocnemius', 'hamstrings')
stretch('1587', 'adductors hamstrings', 'spinalErectors')
stretch('0721', 'wristFlexors wristExtensors')
stretch('1362 1366', 'abdominals', 'spinalErectors anteriorDeltoid')
stretch('1365', 'upperBack', 'posteriorDeltoid')
stretch('1604', 'hipFlexors hamstrings', 'gluteusMaximus obliques')
assign('0257', 'quads', 'hamstrings gastrocnemius', 'mobility')
assign('0020 1368', 'lowerLeg soleus', 'gastrocnemius', 'mobility')
assign('3214 3212 3218 3215 3231 3213', 'hamstrings', 'spinalErectors obliques', 'mobility')
assign('1418', 'hipFlexors', 'gluteusMaximus quads', 'mobility')
assign('1364 3147', 'abdominals', 'gluteusMaximus spinalErectors', 'mobility')
assign('1428', 'forearmRotators wristExtensors wristFlexors', '', 'mobility')
assign('2203 2209', 'pectorals anteriorDeltoid', 'upperBack', 'mobility')
assign('3669', 'obliques upperBack', 'posteriorDeltoid', 'mobility')
assign('1471 3698', 'abdominals hamstrings', 'anteriorDeltoid', 'mobility')


# Static holds, including weighted holds.
def hold(ids, primary, secondary=''):
    assign(ids, primary, secondary, 'isometric')


hold('3297', 'lats anteriorDeltoid', 'abdominals biceps')
hold('3544 0705', 'obliques', 'hipAbductors lateralDeltoid')
hold('3303', 'obliques lats', 'lateralDeltoid triceps')
hold('3301 3299 3300 3298 3315 3314', 'anteriorDeltoid pectorals', 'abdominals triceps serratus')
hold('3296', 'lats abdominals', 'posteriorDeltoid upperBack')
hold('3302', 'anteriorDeltoid lateralDeltoid triceps', 'traps abdominals')
hold('1297', 'pectorals', 'anteriorDeltoid')
hold('3419 3420', 'hipFlexors abdominals', 'quads triceps')
hold('1355', 'lats', 'serratus')
hold('3665 2135', 'abdominals', 'obliques serratus gluteusMaximus')
hold('3645', 'gluteusMaximus', 'hamstrings abdominals')
hold('3548', 'rotatorCuff traps', 'anteriorDeltoid obliques wristFlexors')
hold('2133', 'wristFlexors traps', 'obliques gluteusMaximus quads')


# Conditioning, jumps and explosive lifts can have a rep/weight-based log.
def cardio(ids, primary, secondary=''):
    assign(ids, primary, secondary, 'cardio')


def power(ids, primary, secondary=''):
    assign(ids, primary, secondary, 'power')


cardio('0685 0684 3656 0858', 'quads gluteusMaximus hamstrings', 'hipFlexors gastrocnemius soleus')
cardio('2331 2138 0798 2141 3666 2311 3672 3221 3655', 'quads gluteusMaximus', 'hamstrings gastrocnemius')
cardio('3220 3224 3219 3222 3361 3671 3223 3552', 'quads gluteusMaximus gastrocnemius', 'hipAbductors soleus')
cardio('2612', 'gastrocnemius soleus', 'quads wristFlexors')
cardio('3360 0630 3638 2466', 'hipFlexors abdominals', 'anteriorDeltoid quads')
cardio('3636', 'hipFlexors', 'quads gastrocnemius')
cardio('1160 1201 0501', 'quads gluteusMaximus pectorals', 'anteriorDeltoid triceps abdominals')
cardio('3318 2271', 'obliques anteriorDeltoid', 'pectorals lateralDeltoid')
cardio('3637', 'abdominals lats', 'anteriorDeltoid triceps')
cardio('0128 2139', 'anteriorDeltoid', 'triceps biceps wristFlexors')
cardio('2142', 'lats triceps', 'abdominals gluteusMaximus')
power('0067 0529 0542 3888 0776 0548 0100', 'gluteusMaximus quads traps', 'hamstrings lateralDeltoid wristFlexors')
power('1700 0527 0528 0538 0540 0786', 'anteriorDeltoid triceps quads', 'lateralDeltoid gluteusMaximus')
power('0537 0543 0028', 'gluteusMaximus quads anteriorDeltoid', 'traps triceps hamstrings')
power('0552 0525 0526 0518 0295 0535 0648', 'gluteusMaximus quads traps', 'hamstrings wristFlexors spinalErectors')
power('0549', 'gluteusMaximus hamstrings', 'spinalErectors wristFlexors')
power('1354 1353 0640 1496', 'lats abdominals', 'anteriorDeltoid triceps obliques gluteusMaximus')
power('1750 1302 1303 1304 1305 1312 1273 1275 0492 0545 1306 1310', 'pectorals triceps', 'anteriorDeltoid abdominals')
power('0053 3543 0371 0514 0513 1420 3582 1473 2798 1472 1374', 'quads gluteusMaximus', 'gastrocnemius hamstrings')
power('2459', 'gluteusMaximus quads', 'spinalErectors traps pectorals triceps')


# Deltoid subdivisions. The same shoulder can contribute through two heads in one set.
assign('0977 0978 0041 0107 0161 0162 0164 0310 0309 0387 0392 0419 0834 3641 1332',
       'anteriorDeltoid', 'upperPectorals')
assign('0178 0192 0311 0323 0332 0334 0355 0356 0376 2317 0396 0395 0408 0415 3237 0584 0844',
       'lateralDeltoid', 'traps')
assign('0335 2143', 'lateralDeltoid anteriorDeltoid', 'traps')
assign('0993 0075 0154 0215 0225 0240 0326 3542 2470 0341 0345 0348 0359 2292 0378 0380 '
       '0379 0383 0386 0377 0602 0601 0191', 'posteriorDeltoid', 'upperBack')
assign('1022 0076 3697 0202 0203 0233 0762 1328', 'posteriorDeltoid upperBack', 'biceps')
assign('1017 3541', 'traps', 'posteriorDeltoid rotatorCuff')
assign('0997 1012 0086 0087 0091 0105 1456 1457 0148 0219 0286 2137 0287 0290 0325 0361 '
       '0360 2397 0388 3546 0405 0404 0414 0424 0426 0427 0438 0445 0520 0523 0539 0546 '
       '1438 0547 0553 0587 0590 0603 0869 2318 3122 0747 0765 0766 0772 0774 0788',
       'anteriorDeltoid lateralDeltoid', 'triceps')
assign('3305 0550', 'quads gluteusMaximus anteriorDeltoid', 'triceps lateralDeltoid abdominals')
assign('0120 0119 0121 0123 0246 0363 0437 1765 0775', 'lateralDeltoid traps', 'biceps')
assign('0216 0235 0863 0864', 'rotatorCuff')
assign('0299 2136', 'rotatorCuff lateralDeltoid', 'traps triceps')
assign('3011 3021', 'serratus', 'anteriorDeltoid')
assign('0050 0328', 'anteriorDeltoid', 'upperPectorals triceps serratus')
assign('0759', 'lateralDeltoid', 'traps serratus')


# Upper back, lats and trunk extension.
assign('1018 0095 0220 0305 0304 0329 0406 0580 1439 0604 0746 0767', 'traps')
assign('3012', 'traps upperBack', 'triceps')
assign('0688', 'traps lats', 'upperBack wristFlexors')
assign('1314 1333 1334 1335 1336 0489 0488 0573 1352 0835 3292', 'spinalErectors', 'gluteusMaximus hamstrings')
assign('0988 0990 0027 0049 0064 3017 0118 1317 3156 3158 3162 3161 3166 3165 0159 0160 '
       '0167 1318 0180 0189 0193 1319 0208 1320 1321 1322 1323 0214 0861 0218 0234 0236 '
       '0239 1324 0248 0293 0327 0292 1329 1330 1331 2327 1344 0499 2300 2298 0497 0498 '
       '0522 0541 1345 0571 0574 3200 0581 0588 0589 1356 1348 1349 1350 0606 1351 1313 '
       '0609 1773 3144 1359 0761 1360 1361 0808 0213', 'upperBack lats', 'posteriorDeltoid biceps wristFlexors')
assign('3168 3167 1717 1003', 'upperBack lats quads gluteusMaximus', 'biceps posteriorDeltoid')
assign('3664', 'posteriorDeltoid obliques', 'upperBack lateralDeltoid')
assign('1772', 'upperBack posteriorDeltoid')
assign('3295 3304', 'lats abdominals', 'posteriorDeltoid upperBack wristFlexors')
assign('0521 2464 0244', 'lats upperBack', 'obliques biceps posteriorDeltoid')
assign('0253 0680 1431 1326 1327 0466 0572 0627 0638 0720 2987 0139 0140', 'lats biceps', 'wristFlexors')
assign('0007 3293 0015 0017 1432 0970 0974 3117 3116 0983 1013 3019 0150 0153 2330 0177 '
       '2616 3563 0198 0197 0205 0245 1325 0579 1347 2736 0651 0652 0670 0673 0674 0678 '
       '1763 0818 3290 0841 1429 1367 0232', 'lats', 'upperBack biceps wristFlexors')
assign('1316 0034 0037 0073 0184 3010 2285 1255 0288 1284 1291 0375 1295 0433',
       'lats pectorals', 'triceps')
assign('0022', 'lats pectorals', 'triceps anteriorDeltoid')
assign('0040', 'lats anteriorDeltoid', 'pectorals')
assign('1294', 'lats gluteusMaximus', 'pectorals hamstrings')
assign('0199 0238 0237', 'lats', 'triceps')
assign('0558 0631 1401 3286 3312', 'lats triceps pectorals', 'biceps wristFlexors anteriorDeltoid')
assign('3418 0467', 'lats biceps abdominals', 'hipFlexors wristFlexors')


# Press variants: narrow grip biases triceps even where the source target says pectorals.
assign('0030 0055 2187 1731 0296 2432 0751 1625 1626 0052 0450', 'triceps', 'pectorals anteriorDeltoid')
assign('1719', 'triceps', 'upperPectorals anteriorDeltoid')
assign('0975 0259 2398 0283 0490 1701 2328 0660 1467 0717 1421 0137 1771',
       'triceps', 'pectorals anteriorDeltoid abdominals')
assign('0019 0129 1399 3287 1744 3289 0591 1451 0639 0672 0677 1753 0814 0812 0813 0815 '
       '0830 1754 1755 1767 3288', 'triceps', 'pectorals anteriorDeltoid')
assign('0018 0998 0035 1720 0056 0057 0061 0060 1721 1718 0092 0109 0149 0152 1722 0173 '
       '0860 0176 0186 1723 0194 0201 0200 0204 2406 0207 1724 1725 1726 0231 1727 0241 '
       '2405 1728 0306 0330 1733 0333 1734 0337 1729 0338 0344 0346 1735 0351 1736 0354 '
       '0362 0373 0389 1730 1737 0394 0398 1738 2188 1739 1740 1741 0420 0423 0430 0436 '
       '1742 2189 1746 1747 1748 1749 0448 2186 0449 0453 0607 0637 1752 0816 0172', 'triceps')
assign('1732', 'triceps quads gluteusMaximus', 'abdominals')
assign('0471 1296 3327', 'anteriorDeltoid triceps', 'lateralDeltoid upperPectorals abdominals')
assign('3291', 'anteriorDeltoid triceps', 'hipFlexors quads abdominals')
assign('0048 1618 1619 1620 1623 0047 1257 0169 1265 1266 3545 0314 0316 0321 1281 1282 '
       '0324 1283 1289 1299 1479 0757 0758', 'upperPectorals', 'anteriorDeltoid triceps')
assign('0065 1751 1617 0352 1621 1743 0009 2364 1254 0989 0025 0033 0036 0045 1256 0122 '
       '1258 0151 1260 1261 1267 1268 2144 0251 1430 2462 0289 0301 0303 0340 0343 0342 '
       '1287 1290 1622 1293 1624 0519 0531 1298 0577 0576 1300 3758 1301 3124 0748 0753 '
       '0754 0764 1308 1309 3313 2363', 'pectorals', 'anteriorDeltoid triceps')
assign('0171 0170 0179 1264 1270 0319 1278 1279 1280 0331 3234', 'upperPectorals', 'anteriorDeltoid')
assign('0155 0158 0185 0188 1262 1263 0227 1269 0302 1276 0307 0308 1277 1285 1286 1288 '
       '1292 0458 0596 0856', 'pectorals', 'anteriorDeltoid')
assign('3294 3216 0258 0279 1274 0493 3785 0494 3211 3217 1689 1307 0662 0653 0655 0656 '
       '0659 0658 0663 0666 0699 0725 0803 0806 1311 0642 3662 0661 0778',
       'pectorals', 'anteriorDeltoid triceps abdominals')
assign('3145', 'serratus pectorals', 'anteriorDeltoid triceps abdominals')


# Elbow flexion, grip and wrist actions. Some wrist curls are filed under biceps upstream.
assign('0968 0976 0986 0023 2407 0031 0038 0059 0070 0072 0089 0106 2414 1629 0113 1770 '
       '1769 1630 1631 0868 1632 1634 0182 0190 1633 1636 1637 0195 1638 1641 1642 1643 '
       '1644 0229 1645 0285 2403 1647 1649 1650 1652 1653 0294 2401 0297 1664 0315 0318 '
       '0317 0322 1660 1661 0350 1662 0353 1665 1668 1670 0372 1673 0374 1677 0390 0391 '
       '0393 1679 0402 0416 0418 2321 0421 0422 1680 0428 5201 1682 1627 0446 0447 1458 '
       '0454 1628 2404 2741 0575 0592 1614 3123 1683 0847 0853', 'biceps', 'brachialis wristFlexors')
assign('0080 0081 0110 1635 0206 1413 0209 1654 1414 1667 0382 0384 1675 0403 0425 0429 '
       '0451 0452 1616', 'brachialis', 'biceps wristExtensors')
assign('0165 1639 1640 1646 1648 0298 1657 0313 1659 0312 2402 0320 1663 1666 1669 1671 '
       '0370 1674 1676 1678 1615 0636', 'brachialis biceps', 'wristFlexors')
assign('1672 2293 0439 2294', 'biceps brachialis', 'forearmRotators wristExtensors')
assign('1651 1655 1658 1684', 'biceps quads gluteusMaximus', 'wristFlexors abdominals')
assign('1656', 'biceps abdominals', 'hipFlexors wristFlexors')
assign('3547 3560', 'biceps anteriorDeltoid', 'lateralDeltoid triceps wristFlexors')
assign('0365 0366 0397 1016 1412 0104 0126 0125 0224 0247 1437 1415 0364 0367 0369 0401 '
       '0455 2288 1426 0771 0854', 'wristFlexors')
assign('0994 1411 0079 0082 0210 0358 1441 0368 0385', 'wristExtensors')
assign('0347 2705 0349 2706 0399', 'forearmRotators')
assign('0859', 'wristFlexors wristExtensors')


# Lower body: distinguish quad-dominant work, knee flexion, hinging, and hip isolation.
assign('1004 0029 0039 0042 0043 1461 1462 1545 0046 1436 1435 0063 0101 0127 0291 0413 '
       '3194 0533 0534 3132 1433 3281 0755 1434 0770 0852 0024 0026 1760 2803 3533 0750 '
       '1705 1685 3119', 'quads gluteusMaximus', 'abdominals')
assign('1008 0054 0078 0077 0114 3769 3635 0336 0381 0411 0431 3470 0536 0544 1476 1759 '
       '0769 1460 0987 1001 0068 0099 2810 0410 2796 2812 0768 2368 0809 1687',
       'quads gluteusMaximus', 'hamstrings hipAbductors')
assign('0069 0551 3644', 'quads gluteusMaximus', 'abdominals anteriorDeltoid rotatorCuff')
assign('0051 1410 3142 3643 0098 0097 0124 0740', 'quads gluteusMaximus adductors', 'hipAbductors')
assign('2611 1425 0739 1464 1463 0741 0743 0744 0760 2287', 'quads gluteusMaximus')
assign('0585 3007', 'quads')
assign('1489 0851', 'quads', 'abdominals')
assign('0624', 'quads hipFlexors', 'gluteusMaximus')
assign('0032 0157 0300 0578 0752 0811', 'gluteusMaximus hamstrings', 'quads spinalErectors wristFlexors')
assign('0066', 'gluteusMaximus hamstrings', 'quads spinalErectors obliques wristFlexors')
assign('0074', 'gluteusMaximus spinalErectors', 'hamstrings traps wristFlexors')
assign('0117', 'gluteusMaximus quads adductors', 'hamstrings spinalErectors wristFlexors')
assign('1009 1023 0085 1756 1459 1757 2805 0432 0434 0116 1010',
       'hamstrings gluteusMaximus', 'spinalErectors wristFlexors')
assign('0090 0115 3759 0749 0044 0991 0196 2808', 'hamstrings gluteusMaximus', 'spinalErectors')
assign('0980 1408 1409 3562 0058 0130 0228 3561 3523 2286 3013 1422 0668 3236 0102 0756',
       'gluteusMaximus', 'hamstrings abdominals')
assign('0593 0675 1423 1343 3433', 'gluteusMaximus spinalErectors', 'hamstrings')
assign('0984 0996 0628 0597 3006 0710 1427', 'hipAbductors', 'gluteusMaximus')
assign('1774', 'hipAbductors obliques', 'lateralDeltoid')
assign('0168 0598 3667', 'adductors')
assign('1775', 'adductors obliques', 'lateralDeltoid')
assign('0016 3235 0339 3193 0496 2400 0582 0586 3195 0599 0697 1766 0696 0795',
       'hamstrings', 'gastrocnemius')
assign('1417 0730', 'hamstrings', 'gluteusMaximus gastrocnemius')
assign('0999 1369 1370 1372 0108 0111 1373 1375 1376 0284 0409 0417 1382 3241 3240 1383 '
       '1384 2289 1253 2315 1385 0605 1386 1387 0727 0738 1391 0742 2334 1392 1393 0773 '
       '1396 1490 1397 0833', 'gastrocnemius', 'soleus')
assign('0088 1371 1379 0400 1380 1381 2335 0594 1395', 'soleus', 'gastrocnemius')
assign('1000 0763 1394', 'lowerLeg', 'gastrocnemius')


# Core: hip flexion, trunk flexion, anti-rotation and multi-joint combinations.
assign('0001 3204 1758 0969 0981 0992 1014 0138 0873 0242 0260 0282 0456 0457 2429 0469 '
       '3202 0484 0491 0507 0570 0600 0865 3203 0650 0872 0735 3679 2206 0807 0871 3670',
       'abdominals', 'hipFlexors')
assign('1005 0870 0175 0212 0226 0874 0267 0271 0272 0274 3016 0276 0277 0508 3640 1452 '
       '0595 3760 0634 3201 2297 0832 0840', 'abdominals', 'obliques')
assign('0002 0006 0014 0979 0985 1011 1007 1015 0094 0096 0112 0174 0211 2399 0222 0221 '
       '0223 0230 0243 0862 0407 0495 0562 0583 1495 0635 0687 0691 0709 0777 2329 0846 '
       '0845 2371 0849 0850 3639 1416 0500', 'obliques', 'abdominals')
assign('0003 0012 0972 1468 0262 0443 2312 2802 2801', 'obliques abdominals', 'hipFlexors')
assign('2355 2333 0011 0010 1764 0472 0473 0474 0475 0866', 'abdominals hipFlexors', 'wristFlexors lats')
assign('1761 0476', 'obliques hipFlexors', 'abdominals wristFlexors lats')
assign('0013 1002 2799 2800 2963 0620 0689 0826 0459 0555', 'hipFlexors', 'abdominals quads')
assign('0971 0084 0083 0103 2204 0796 0805 0857', 'abdominals', 'lats serratus obliques')
assign('0071 0641', 'abdominals anteriorDeltoid', 'triceps hipFlexors')
assign('0464 3239 3699', 'obliques abdominals', 'anteriorDeltoid serratus')
assign('0517 0530 0554', 'obliques', 'gluteusMaximus hamstrings rotatorCuff')
assign('0524', 'obliques anteriorDeltoid', 'triceps gluteusMaximus')
assign('0532', 'obliques gluteusMaximus', 'hamstrings wristFlexors')
assign('1688 1686', 'quads gluteusMaximus', 'obliques')
assign('1707', 'obliques spinalErectors')
assign('0664', 'pectorals obliques', 'triceps anteriorDeltoid')
assign('3663 1466', 'gluteusMaximus obliques', 'hamstrings abdominals')


# Immutable compact control from the v0.1 distribution at a7289ca (see README).
BASELINE_REVIEWED = {
    '0025': ('chest', 'triceps shoulders'), '0027': ('back', 'biceps forearms'),
    '0031': ('biceps', 'forearms'), '0032': ('glutes hamstrings', 'back quads forearms'),
    '0033': ('chest', 'triceps shoulders'), '0042': ('quads glutes', 'core'),
    '0043': ('quads glutes', 'core'), '0047': ('chest', 'shoulders triceps'),
    '0054': ('quads glutes', 'hamstrings'), '0085': ('hamstrings glutes', 'back forearms'),
    '1372': ('calves', ''), '0126': ('forearms', ''), '0125': ('forearms', ''),
    '1411': ('forearms', ''), '1412': ('forearms', ''), '0079': ('forearms', ''),
    '0082': ('forearms', ''), '0104': ('forearms', ''),
    '0178': ('shoulders', 'back'), '0201': ('triceps', ''),
    '0861': ('back', 'biceps forearms'), '1326': ('back biceps', 'forearms'),
    '0267': ('core', ''), '0289': ('chest', 'triceps shoulders'),
    '0294': ('biceps', 'forearms'), '0308': ('chest', 'shoulders'),
    '1760': ('quads glutes', 'core'), '0313': ('biceps', 'forearms'),
    '0314': ('chest', 'shoulders triceps'), '0334': ('shoulders', 'back'),
    '1379': ('calves', ''), '0405': ('shoulders', 'triceps'),
    '0585': ('quads', ''), '0586': ('hamstrings', 'calves'),
    '0599': ('hamstrings', 'calves'), '0652': ('back', 'biceps forearms'),
    '0662': ('chest', 'triceps shoulders core'), '0770': ('quads glutes', 'core'),
}
BASELINE_EXCLUDED = (
    '0020 0257 0501 0613 0630 0643 0669 0684 0685 0690 0705 0716 0721 0794 0798 0817 '
    '1160 1167 1201 1259 1271 1272 1297 1338 1339 1341 1342 1346 1355 1358 1362 1363 '
    '1365 1366 1377 1378 1388 1389 1390 1398 1403 1405 1407 1419 1424 1494 1511 1512 '
    '1548 1559 1560 1564 1576 1582 1585 1587 1599 1604 1708 1709 1710 1712 1713 1714 '
    '1716 1745 2135 2138 2141 2202 2205 2207 2208 2311 2331 2567 2571 2612 3219 3220 '
    '3221 3222 3223 3224 3296 3297 3298 3299 3300 3301 3302 3303 3314 3315 3318 3360 '
    '3361 3419 3420 3544 3636 3637 3638 3642 3645 3655 3656 3665 3666 3671 3672 '
).split()
CATALOG_SHA = '76aa348a8bb05092696867be84a3eccd3f3766bfd86ae404bdfdde044eb7be36'


def audit():
    assert hashlib.sha256(CATALOG.read_bytes()).hexdigest() == CATALOG_SHA, 'Re-review changed catalog'
    source = json.loads(CATALOG.read_text())
    modes = json.loads(MODES.read_text())
    names = json.loads((ROOT / 'Data/ExerciseNames.zh.json').read_text())
    translations = json.loads((ROOT / 'Scripts/localization/domain.json').read_text())
    regions = {key.split('.')[-1] for key in translations if key.startswith('domain.region.')}
    items = {row['id']: row for row in source['exercises']}
    assert len(source['exercises']) == len(items) == 1324
    assert assignments.keys() == items.keys() == modes.keys() == names.keys()
    assert set(BASELINE_REVIEWED) <= items.keys() and set(BASELINE_EXCLUDED) <= items.keys()
    assert len(BASELINE_REVIEWED) == 38 and len(set(BASELINE_EXCLUDED)) == 111
    assert set(BASELINE_EXCLUDED).isdisjoint(BASELINE_REVIEWED)
    seen = set()
    for key, row in items.items():
        assert row['nameZh'] == names[key] and row['nameZh'].strip() and row['nameEn'].strip(), key
        for pattern, zh in [(r'\bleft\b', '左'), (r'\bright\b', '右'), (r'\bside-to-side\b', '左右'),
                            (r'\b(?:one|single)[ -](?:arm|leg)\b', '单')]:
            if re.search(pattern, row['nameEn']):
                assert zh in row['nameZh'] or '一' in row['nameZh'], key
        entry = assignments[key]
        seen.update(entry['primaryRegions'] + entry['secondaryRegions'])
        if entry['loadType'] == 'resistance':
            assert modes[key] in {'strength', 'repetitions'}, key
            assert row['bodyPart'] != 'cardio' and 'stretch' not in row['nameEn'], key
        if key in BASELINE_REVIEWED:
            assert entry['loadType'] == 'resistance', key
    assert seen == regions, seen ^ regions
    for ids in ['0043 1461 1462', '0739 1464 1463', '0437 1765', '0396 0395', '2801 2802']:
        first, *others = ids.split()
        assert all(assignments[key] == assignments[first] for key in others), ids
    for key in '0030 1719 2187 2432 0751 1625 1626'.split():
        assert assignments[key]['primaryRegions'] == ['triceps']
    baseline = {key: dict(primary=p.split(), secondary=s.split())
                for key, (p, s) in sorted(BASELINE_REVIEWED.items())}
    header = dict(version='exercise-muscles-v1.0', catalogCommit=source['source']['commit'],
                  review='Engineering text review only. No professional or EMG validation.',
                  baseline=dict(mapped=baseline, notApplicable=BASELINE_EXCLUDED))
    entries = [dict(exerciseID=key, name=items[key]['nameEn'], **assignments[key])
               for key in sorted(items)]
    text = json.dumps(header, ensure_ascii=False, indent=2)[:-2] + ',\n  "entries": [\n'
    text += ',\n'.join('    ' + json.dumps(row, ensure_ascii=False, separators=(',', ': '))
                       for row in entries)
    return text + '\n  ]\n}\n'


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--write', action='store_true')
    arguments = parser.parse_args()
    contents = audit()
    if arguments.write:
        OUTPUT.write_text(contents)
    else:
        assert OUTPUT.read_text() == contents, 'ExerciseMuscleMap.json is stale'
    print(len(assignments), dict(Counter(row['loadType'] for row in assignments.values())))
