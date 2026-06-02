/*
   Licensed to the Apache Software Foundation (ASF) under one or more
   contributor license agreements.  See the NOTICE file distributed with
   this work for additional information regarding copyright ownership.
   The ASF licenses this file to You under the Apache License, Version 2.0
   (the "License"); you may not use this file except in compliance with
   the License.  You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
*/
var showControllersOnly = false;
var seriesFilter = "";
var filtersOnlySampleSeries = true;

/*
 * Add header in statistics table to group metrics by category
 * format
 *
 */
function summaryTableHeader(header) {
    var newRow = header.insertRow(-1);
    newRow.className = "tablesorter-no-sort";
    var cell = document.createElement('th');
    cell.setAttribute("data-sorter", false);
    cell.colSpan = 1;
    cell.innerHTML = "Requests";
    newRow.appendChild(cell);

    cell = document.createElement('th');
    cell.setAttribute("data-sorter", false);
    cell.colSpan = 3;
    cell.innerHTML = "Executions";
    newRow.appendChild(cell);

    cell = document.createElement('th');
    cell.setAttribute("data-sorter", false);
    cell.colSpan = 7;
    cell.innerHTML = "Response Times (ms)";
    newRow.appendChild(cell);

    cell = document.createElement('th');
    cell.setAttribute("data-sorter", false);
    cell.colSpan = 1;
    cell.innerHTML = "Throughput";
    newRow.appendChild(cell);

    cell = document.createElement('th');
    cell.setAttribute("data-sorter", false);
    cell.colSpan = 2;
    cell.innerHTML = "Network (KB/sec)";
    newRow.appendChild(cell);
}

/*
 * Populates the table identified by id parameter with the specified data and
 * format
 *
 */
function createTable(table, info, formatter, defaultSorts, seriesIndex, headerCreator) {
    var tableRef = table[0];

    // Create header and populate it with data.titles array
    var header = tableRef.createTHead();

    // Call callback is available
    if(headerCreator) {
        headerCreator(header);
    }

    var newRow = header.insertRow(-1);
    for (var index = 0; index < info.titles.length; index++) {
        var cell = document.createElement('th');
        cell.innerHTML = info.titles[index];
        newRow.appendChild(cell);
    }

    var tBody;

    // Create overall body if defined
    if(info.overall){
        tBody = document.createElement('tbody');
        tBody.className = "tablesorter-no-sort";
        tableRef.appendChild(tBody);
        var newRow = tBody.insertRow(-1);
        var data = info.overall.data;
        for(var index=0;index < data.length; index++){
            var cell = newRow.insertCell(-1);
            cell.innerHTML = formatter ? formatter(index, data[index]): data[index];
        }
    }

    // Create regular body
    tBody = document.createElement('tbody');
    tableRef.appendChild(tBody);

    var regexp;
    if(seriesFilter) {
        regexp = new RegExp(seriesFilter, 'i');
    }
    // Populate body with data.items array
    for(var index=0; index < info.items.length; index++){
        var item = info.items[index];
        if((!regexp || filtersOnlySampleSeries && !info.supportsControllersDiscrimination || regexp.test(item.data[seriesIndex]))
                &&
                (!showControllersOnly || !info.supportsControllersDiscrimination || item.isController)){
            if(item.data.length > 0) {
                var newRow = tBody.insertRow(-1);
                for(var col=0; col < item.data.length; col++){
                    var cell = newRow.insertCell(-1);
                    cell.innerHTML = formatter ? formatter(col, item.data[col]) : item.data[col];
                }
            }
        }
    }

    // Add support of columns sort
    table.tablesorter({sortList : defaultSorts});
}

$(document).ready(function() {

    // Customize table sorter default options
    $.extend( $.tablesorter.defaults, {
        theme: 'blue',
        cssInfoBlock: "tablesorter-no-sort",
        widthFixed: true,
        widgets: ['zebra']
    });

    var data = {"OkPercent": 91.98479875626188, "KoPercent": 8.015201243738124};
    var dataset = [
        {
            "label" : "FAIL",
            "data" : data.KoPercent,
            "color" : "#FF6347"
        },
        {
            "label" : "PASS",
            "data" : data.OkPercent,
            "color" : "#9ACD32"
        }];
    $.plot($("#flot-requests-summary"), dataset, {
        series : {
            pie : {
                show : true,
                radius : 1,
                label : {
                    show : true,
                    radius : 3 / 4,
                    formatter : function(label, series) {
                        return '<div style="font-size:8pt;text-align:center;padding:2px;color:white;">'
                            + label
                            + '<br/>'
                            + Math.round10(series.percent, -2)
                            + '%</div>';
                    },
                    background : {
                        opacity : 0.5,
                        color : '#000'
                    }
                }
            }
        },
        legend : {
            show : true
        }
    });

    // Creates APDEX table
    createTable($("#apdexTable"), {"supportsControllersDiscrimination": true, "overall": {"data": [0.6621926852575797, 500, 1500, "Total"], "isController": false}, "titles": ["Apdex", "T (Toleration threshold)", "F (Frustration threshold)", "Label"], "items": [{"data": [0.45323741007194246, 500, 1500, "TX_PUT_Pet_Update"], "isController": true}, {"data": [0.5, 500, 1500, "POST /v2/pet"], "isController": false}, {"data": [0.8970588235294118, 500, 1500, "DELETE /v2/pet/{petId}"], "isController": false}, {"data": [0.8928974069898534, 500, 1500, "GET /v2/store/order/{orderId}"], "isController": false}, {"data": [0.45323741007194246, 500, 1500, "PUT /v2/pet"], "isController": false}, {"data": [0.6370786516853932, 500, 1500, "GET /v2/pet/{petId}"], "isController": false}, {"data": [0.4537037037037037, 500, 1500, "POST /v2/store/order"], "isController": false}, {"data": [0.8910112359550562, 500, 1500, "TX_GET_Store_OrderById"], "isController": true}, {"data": [0.9988950276243094, 500, 1500, "GET /v2/store/inventory"], "isController": false}, {"data": [0.6391061452513966, 500, 1500, "TX_GET_Pet_ById"], "isController": true}, {"data": [0.5, 500, 1500, "POST /v2/user/login"], "isController": false}, {"data": [0.9989023051591658, 500, 1500, "TX_GET_Store_Inventory"], "isController": true}, {"data": [0.5, 500, 1500, "GET /v2/pet/findByStatus"], "isController": false}, {"data": [0.4577205882352941, 500, 1500, "TX_POST_Store_PlaceOrder"], "isController": true}, {"data": [0.5, 500, 1500, "TX_POST_User_Login"], "isController": true}, {"data": [0.5036231884057971, 500, 1500, "TX_POST_Pet_Create"], "isController": true}, {"data": [0.5, 500, 1500, "TX_GET_Pet_FindByStatus"], "isController": true}, {"data": [0.8970588235294118, 500, 1500, "TX_DELETE_Pet_Remove"], "isController": true}]}, function(index, item){
        switch(index){
            case 0:
                item = item.toFixed(3);
                break;
            case 1:
            case 2:
                item = formatDuration(item);
                break;
        }
        return item;
    }, [[0, 0]], 3);

    // Create statistics table
    createTable($("#statisticsTable"), {"supportsControllersDiscrimination": true, "overall": {"data": ["Total", 5789, 464, 8.015201243738124, 608.2397650716867, 0, 2483, 526.0, 1060.0, 1086.5, 1147.2000000000007, 30.578342145713275, 725.6784317936318, 6.785566255935811], "isController": false}, "titles": ["Label", "#Samples", "FAIL", "Error %", "Average", "Min", "Max", "Median", "90th pct", "95th pct", "99th pct", "Transactions/s", "Received", "Sent"], "items": [{"data": ["TX_PUT_Pet_Update", 139, 13, 9.352517985611511, 549.9136690647485, 517, 660, 542.0, 587.0, 600.0, 656.8, 0.7523273435808617, 0.4222274420193765, 0.3014573805206755], "isController": true}, {"data": ["POST /v2/pet", 273, 0, 0.0, 548.4945054945056, 517, 650, 543.0, 580.6, 601.0, 638.52, 1.4861833939420335, 0.8453348539947303, 0.5929220600924373], "isController": false}, {"data": ["DELETE /v2/pet/{petId}", 68, 7, 10.294117647058824, 269.67647058823536, 251, 319, 266.0, 291.0, 296.65, 319.0, 0.37795205567011453, 0.17146035567789591, 0.07767796226871279], "isController": false}, {"data": ["GET /v2/store/order/{orderId}", 887, 95, 10.710259301014656, 274.6843291995493, 250, 417, 266.0, 304.0, 318.0, 365.12, 4.873224734225201, 2.4954319956459634, 0.9358292499931326], "isController": false}, {"data": ["PUT /v2/pet", 139, 13, 9.352517985611511, 549.9136690647485, 517, 660, 542.0, 587.0, 600.0, 656.8, 0.7546964925616245, 0.4235570756189597, 0.3024066979313715], "isController": false}, {"data": ["GET /v2/pet/{petId}", 890, 323, 36.29213483146067, 275.39101123595515, 249, 513, 267.0, 306.9, 324.0, 364.72000000000025, 4.876044377482537, 2.6156894175455414, 0.8973888422818792], "isController": false}, {"data": ["POST /v2/store/order", 270, 25, 9.25925925925926, 545.4629629629628, 517, 660, 541.5, 574.0, 585.45, 639.8700000000001, 1.491341931563976, 0.7593610186693917, 0.5044876187550057], "isController": false}, {"data": ["TX_GET_Store_OrderById", 890, 95, 10.674157303370787, 276.865168539326, 0, 1731, 266.0, 304.0, 318.44999999999993, 368.3600000000001, 4.869321632371689, 2.4850285029708337, 0.9319277640923093], "isController": true}, {"data": ["GET /v2/store/inventory", 905, 1, 0.11049723756906077, 275.1182320441985, 248, 384, 267.0, 305.4, 323.0, 358.75999999999976, 4.914925624412788, 2.632544309004904, 0.9503469469079415], "isController": false}, {"data": ["TX_GET_Pet_ById", 895, 323, 36.089385474860336, 273.85251396648044, 0, 513, 267.0, 306.4, 324.0, 364.3199999999997, 4.881960202478617, 2.6042323646006067, 0.8934581648057034], "isController": true}, {"data": ["POST /v2/user/login", 1407, 0, 0.0, 1057.1194029850778, 990, 1471, 1050.0, 1109.2, 1132.0, 1194.7600000000002, 7.43197916721689, 4.078146706317974, 1.6475188192951504], "isController": false}, {"data": ["TX_GET_Store_Inventory", 911, 1, 0.10976948408342481, 273.30625686059244, 0, 384, 267.0, 305.0, 323.0, 358.52, 4.897586151282189, 2.605979685231977, 0.9407571333530456], "isController": true}, {"data": ["GET /v2/pet/findByStatus", 900, 0, 0.0, 966.2966666666664, 923, 1183, 962.0, 1000.0, 1013.9499999999999, 1054.98, 4.856123841949356, 723.1917251228194, 1.0243386229111924], "isController": false}, {"data": ["TX_POST_Store_PlaceOrder", 272, 25, 9.191176470588236, 541.4522058823528, 0, 660, 541.0, 574.0, 585.3499999999999, 639.81, 1.4851701393439043, 0.7506580375278469, 0.49870572302395927], "isController": true}, {"data": ["TX_POST_User_Login", 1416, 0, 0.0, 1056.6814971751432, 0, 2483, 1050.0, 1113.0, 1136.1499999999999, 1230.1499999999996, 7.4382639848293035, 4.055653028098358, 1.6384316625912054], "isController": true}, {"data": ["TX_POST_Pet_Create", 276, 0, 0.0, 546.9673913043479, 0, 1796, 542.5, 581.3, 601.15, 642.3000000000002, 1.487357461576599, 0.8368069776465263, 0.5869405653170874], "isController": true}, {"data": ["TX_GET_Pet_FindByStatus", 905, 0, 0.0, 968.1038674033148, 0, 2390, 962.0, 1002.0, 1018.6999999999999, 1085.979999999999, 4.865539080224944, 720.5905957580429, 1.0206543478027117], "isController": true}, {"data": ["TX_DELETE_Pet_Remove", 68, 7, 10.294117647058824, 269.67647058823536, 251, 319, 266.0, 291.0, 296.65, 319.0, 0.3783326656874527, 0.17163302183480217, 0.0777561865040949], "isController": true}]}, function(index, item){
        switch(index){
            // Errors pct
            case 3:
                item = item.toFixed(2) + '%';
                break;
            // Mean
            case 4:
            // Mean
            case 7:
            // Median
            case 8:
            // Percentile 1
            case 9:
            // Percentile 2
            case 10:
            // Percentile 3
            case 11:
            // Throughput
            case 12:
            // Kbytes/s
            case 13:
            // Sent Kbytes/s
                item = item.toFixed(2);
                break;
        }
        return item;
    }, [[0, 0]], 0, summaryTableHeader);

    // Create error table
    createTable($("#errorsTable"), {"supportsControllersDiscrimination": false, "titles": ["Type of error", "Number of errors", "% in errors", "% in all samples"], "items": [{"data": ["400/Bad Request", 38, 8.189655172413794, 0.6564173432371739], "isController": false}, {"data": ["500/Server Error", 1, 0.21551724137931033, 0.017274140611504576], "isController": false}, {"data": ["404/Not Found", 425, 91.59482758620689, 7.341509759889446], "isController": false}]}, function(index, item){
        switch(index){
            case 2:
            case 3:
                item = item.toFixed(2) + '%';
                break;
        }
        return item;
    }, [[1, 1]]);

        // Create top5 errors by sampler
    createTable($("#top5ErrorsBySamplerTable"), {"supportsControllersDiscrimination": false, "overall": {"data": ["Total", 5789, 464, "404/Not Found", 425, "400/Bad Request", 38, "500/Server Error", 1, "", "", "", ""], "isController": false}, "titles": ["Sample", "#Samples", "#Errors", "Error", "#Errors", "Error", "#Errors", "Error", "#Errors", "Error", "#Errors", "Error", "#Errors"], "items": [{"data": [], "isController": false}, {"data": [], "isController": false}, {"data": ["DELETE /v2/pet/{petId}", 68, 7, "404/Not Found", 7, "", "", "", "", "", "", "", ""], "isController": false}, {"data": ["GET /v2/store/order/{orderId}", 887, 95, "404/Not Found", 95, "", "", "", "", "", "", "", ""], "isController": false}, {"data": ["PUT /v2/pet", 139, 13, "400/Bad Request", 13, "", "", "", "", "", "", "", ""], "isController": false}, {"data": ["GET /v2/pet/{petId}", 890, 323, "404/Not Found", 323, "", "", "", "", "", "", "", ""], "isController": false}, {"data": ["POST /v2/store/order", 270, 25, "400/Bad Request", 25, "", "", "", "", "", "", "", ""], "isController": false}, {"data": [], "isController": false}, {"data": ["GET /v2/store/inventory", 905, 1, "500/Server Error", 1, "", "", "", "", "", "", "", ""], "isController": false}, {"data": [], "isController": false}, {"data": [], "isController": false}, {"data": [], "isController": false}, {"data": [], "isController": false}, {"data": [], "isController": false}, {"data": [], "isController": false}, {"data": [], "isController": false}, {"data": [], "isController": false}, {"data": [], "isController": false}]}, function(index, item){
        return item;
    }, [[0, 0]], 0);

});
