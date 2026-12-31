
$("select[name='network-io'],select[name='disk-io']").change(function(){
    var key = $(this).val(),type = $(this).attr('name')
    if(type == 'network-io'){
      if(key == 'all') key = '';
      bt.set_cookie('network_io_key',key);
    }else{
      bt.set_cookie('disk_io_key',key);
    }
});
$('.tabs-nav span').click(function () { 
  var indexs = $(this).index();
  $(this).addClass('active').siblings().removeClass('active')
  $('.tabs-content .tabs-item:eq('+ indexs +')').addClass('tabs-active').siblings().removeClass('tabs-active')
  $('.tabs-down select:eq('+ indexs +')').removeClass('hide').siblings().addClass('hide')
  switch(indexs){
    case 0:
      index.net.table.resize();
    break;
    case 1:
      index.iostat.table.resize();
    break;
  }
})



var interval_stop = false;
var index = {
    warning_list:[],
    warning_num:0,
    series_option:{},// 配置项
    chart_json:{}, // 所有图表echarts对象
    chart_view:{}, // 磁盘echarts对象
    disk_view:[], // 释放内存标记
    chart_result:null,
    release:false,
    load_config:[{
        title: '运行堵塞',
    	val: 90,
    	color: '#dd2f00'
    },{
        title: '运行缓慢',
    	val: 80,
    	color: '#ff9900'
    },{
        title: '运行正常',
    	val: 70,
    	color: '#0052d9'
    },{
        title: '运行流畅',
    	val: 30,
    	color: '#0052d9'
    }],
    release:false,
    interval: {
        limit: 10,
        count: 0,
        task_id: 0,
        start: function () {
            var _this = this;
            _this.count = 0;
            _this.task_id = setInterval(function () {
                if (_this.count >= _this.limit) {
                    _this.reload();
                    return;
                }
                _this.count++;
                if (!interval_stop) index.reander_system_info();
            }, 3000)
        },
        reload: function () {
            var _this = this;
            if (_this) clearInterval(_this.task_id);
            _this.start();
        }
    },
    net: {
        table: null,
        data: {
            uData: [],
            dData: [],
            aData: []
        },
        init: function () {
            //流量图表
            index.net.table = echarts.init(document.getElementById('NetImg'));
            var obj = {};
            obj.dataZoom = [];
            obj.unit = lan.index.unit + ':KB/s';
            obj.tData = index.net.data.aData;
            obj.formatter = function(config){
              var _config = config,_tips = '';
              for(var i=0;i < config.length;i++){
                if(typeof config[i].data == "undefined") return false
                _tips +=  '<span style="display: inline-block;width: 10px;height: 10px;margin-rigth:10px;border-radius: 50%;background: '+ config[i].color +';"></span>  '+ config[i].seriesName +'：'+ (parseFloat(config[i].data)).toFixed(2) + ' KB/s' + ( config.length-1 !== i?'<br />':'')
              }
              return "时间："+ _config[0].axisValue +"<br />" + _tips;
            }
            obj.list = [];
            obj.list.push({ name: lan.index.net_up, data: index.net.data.uData, circle: 'circle', itemStyle: { normal: { color: '#f7b851' } }, areaStyle: { normal: { color: new echarts.graphic.LinearGradient(0, 0, 0, 1, [{ offset: 0, color: 'rgba(255, 140, 0,1)' }, { offset: 1, color: 'rgba(255, 140, 0,.4' }], false) } }, lineStyle: { normal: { width: 1, color: '#f7b851' } } });
            obj.list.push({ name: lan.index.net_down, data: index.net.data.dData, circle: 'circle', itemStyle: { normal: { color: '#52a9ff' } }, areaStyle: { normal: { color: new echarts.graphic.LinearGradient(0, 0, 0, 1, [{ offset: 0, color: 'rgba(30, 144, 255,1)' }, { offset: 1, color: 'rgba(30, 144, 255,.4)' }], false) } }, lineStyle: { normal: { width: 1, color: '#52a9ff' } } });
            option = bt.control.format_option(obj)

            index.net.table.setOption(option);
            window.addEventListener("resize", function () {
                index.net.table.resize();
            });
        },
        add: function (up, down) {
            var _net = this;
            var limit = 8;
            var d = new Date()
            if (_net.data.uData.length >= limit) _net.data.uData.splice(0, 1);
            if (_net.data.dData.length >= limit) _net.data.dData.splice(0, 1);
            if (_net.data.aData.length >= limit) _net.data.aData.splice(0, 1);
            _net.data.uData.push(up);
            _net.data.dData.push(down);
            _net.data.aData.push(d.getHours() + ':' + d.getMinutes() + ':' + d.getSeconds());
        }
    },
    iostat: {
      table: null,
      data: {
          uData: [],
          dData: [],
          aData: [],
          tipsData:[]
      },
      init: function () {
          //流量图表
          index.iostat.table = echarts.init(document.getElementById('IoStat'));
          var obj = {};
          obj.dataZoom = [];
          obj.unit = lan.index.unit + ':MB/s';
          obj.tData = index.iostat.data.aData;
          obj.formatter = function(config){
            var _config = config,_tips = "时间："+ _config[0].axisValue +"<br />",options =  {
              read_bytes:  '读取字节数',
              read_count:  '读取次数 ',
              read_merged_count: '合并读取次数',
              read_time: '读取延迟',
              write_bytes:  '写入字节数',
              write_count:  '写入次数',
              write_merged_count: '合并写入次数',
              write_time: '写入延迟',
            },data = index.iostat.data.tipsData[config[0].dataIndex],list = ['read_count','write_count','read_merged_count','write_merged_count','read_time','write_time',]
            for(var i=0;i < config.length;i++){
              if(typeof config[i].data == "undefined") return false
              _tips +=  '<span style="display: inline-block;width: 10px;height: 10px;border-radius: 50%;background: '+ config[i].color +';"></span>&nbsp;&nbsp;<span>'+ config[i].seriesName +'：'+ (parseFloat(config[i].data)).toFixed(2) + ' MB/s' + '</span><br />'
            }
            $.each(list,function(index,item){
              _tips += '<span style="display: inline-block;width: 10px;height: 10px;"></span>&nbsp;&nbsp;<span style="'+ (item.indexOf('time') > -1?('color:'+ ((data[item] > 100 && data[item] < 1000)?'#ff9900':(data[item] >= 1000?'red':'#0052d9'))):'') +'">'+  options[item] +'：' +   data[item]  + (item.indexOf('time') > -1 ?' ms':' 次/秒')  +  '</span><br />'
            })
            return _tips;
          }
          obj.list = [];
          obj.list.push({ name: '读取字节数', data: index.iostat.data.uData, circle: 'circle', itemStyle: { normal: { color: '#FF4683' } }, areaStyle: { normal: { color: new echarts.graphic.LinearGradient(0, 0, 0, 1, [{ offset: 0, color: 'rgba(255,70,131,1)' }, { offset: 1, color: 'rgba(255,70,131,.4' }], false) } }, lineStyle: { normal: { width: 1, color: '#FF4683' } } });
          obj.list.push({ name: '写入字节数', data: index.iostat.data.dData, circle: 'circle', itemStyle: { normal: { color: '#6CC0CF' } }, areaStyle: { normal: { color: new echarts.graphic.LinearGradient(0, 0, 0, 1, [{ offset: 0, color: 'rgba(108,192,207,1)' }, { offset: 1, color: 'rgba(108,192,207,.4)' }], false) } }, lineStyle: { normal: { width: 1, color: '#6CC0CF' } } });
          option = bt.control.format_option(obj)
          index.iostat.table.setOption(option);
          window.addEventListener("resize", function () {
            index.iostat.table.resize();
          });
      },
      add: function (read, write,data) {
        var _disk = this;
        var limit = 8;
        var d = new Date()
        if (_disk.data.uData.length >= limit) _disk.data.uData.splice(0, 1);
        if (_disk.data.dData.length >= limit) _disk.data.dData.splice(0, 1);
        if (_disk.data.aData.length >= limit) _disk.data.aData.splice(0, 1);
        if (_disk.data.tipsData.length >= limit) _disk.data.tipsData.splice(0, 1);
        _disk.data.uData.push(read);
        _disk.data.dData.push(write);
        _disk.data.tipsData.push(data);
        _disk.data.aData.push(d.getHours() + ':' + d.getMinutes() + ':' + d.getSeconds());
      }
    },
    get_init: function () {
        var _this = this;
        _this.reander_system_info(function(rdata){
            // 负载悬浮事件
            $('#loadChart').hover(function () {
              var arry = [
                ['最近1分钟平均负载',rdata.load.one],
                ['最近5分钟平均负载',rdata.load.five],
                ['最近15分钟平均负载',rdata.load.fifteen]
              ],tips = '';
              $.each(arry || [],function (index,item){ 
                tips += item[0]+'：'+ item[1] +'</br>';
              })
              $.each(rdata.cpu_times || {},function (key,item){ 
                tips += key +'：'+ item +'</br>';
              })
              // '最近1分钟平均负载：' + rdata.load.one + '</br>最近5分钟平均负载：' + rdata.load.five + '</br>最近15分钟平均负载：' + rdata.load.fifteen + ''
              layer.tips(tips, this, { time: 0, tips: [1, '#999'] });
            }, function(){
                layer.closeAll('tips');
            })
            
            // cpu悬浮事件
            $('#cpuChart').hover(function () {
                var cpuText = '';
            	for (var i = 1; i < rdata.cpu[2].length + 1; i++) {
            		var cpuUse = parseFloat(rdata.cpu[2][i - 1] == 0 ? 0 : rdata.cpu[2][i - 1]).toFixed(1)
            		if (i % 2 != 0) {
            			cpuText += 'CPU-' + i + '：' + cpuUse + '%&nbsp;|&nbsp;'
            		} else {
            			cpuText += 'CPU-' + i + '：' + cpuUse + '%'
            			cpuText += `\n`
            		}
            	}
                
                layer.tips(rdata.cpu[3] + "</br>" + rdata.cpu[5] + "个物理CPU，" + (rdata.cpu[4]) + "个物理核心，" + rdata.cpu[1]+"个逻辑核心</br>"+ cpuText, this, { time: 0, tips: [1, '#999'] });
            }, function(){
                layer.closeAll('tips');
            })
            
            $('#memChart').hover(function(){
                $(this).append('<div class="mem_mask shine_green" title="点击清理内存"><div class="men_inside_mask"></div><div class="mem-re-con" style="display:block"></div></div>');
                $(this).find('.mem_mask .mem-re-con').animate({top:'5px'},400);
                $(this).next().hide();
            },function(){
                $(this).find('.mem_mask').remove()
                $(this).next().show();
            }).click(function(){
                var that = $(this);
                var data = _this.chart_result.mem;
                bt.show_confirm('真的要释放内存吗？', '<font style="color:red;">若您的站点处于有大量访问的状态，释放内存可能带来无法预测的后果，您确定现在就释放内存吗？</font>', function () {
                    _this.release = true
                    var option = JSON.parse(JSON.stringify(_this.series_option));
                    // 释放中...
            	    var count = ''
            	    var setInter = setInterval(function(){
            	        if(count == '...'){
            	            count = '.'
            	        }else{
            	            count += '.'
            	        }
            	        option.series[0].detail.formatter = "释放中" + count
            	        option.series[0].detail.fontSize = 15
            	        option.series[0].data[0].value = 0
            	        _this.chart_view.mem.setOption(option, true)
            	        that.next().hide()
            	    },400)
        	        // 释放接口请求 
        	        bt.system.re_memory(function (res) {
        	            that.next().show()
        	            clearInterval(setInter)
        	            option.series[0].detail = $.extend(option.series[0].detail,{
        	                formatter:"已释放\n"+ bt.format_size(data.memRealUsed - res.memRealUsed),
        	                lineHeight:18,
        	                padding:[5,0]
        	            })
            	        _this.chart_view.mem.setOption(option,true)
            	        setTimeout(function() {
            	            _this.release = false;
            	            _this.chart_result.mem = res;
            	            _this.chart_active('mem');
            	        }, 2000);
        	        })
                })
            })
            
            // 磁盘悬浮事件
            for(var i = 0; i < rdata.disk.length; i++){
                var disk = rdata.disk[i],texts = "基础信息</br>"
                texts += "文件系统：" + disk.filesystem + "</br>"
                texts += "类型：" + disk.type + "</br>"
                texts += "挂载点：" + disk.path + "</br>"
                texts += "<strong>Inode信息:</strong></br>"
                texts += "总数：" + disk.inodes[0] + "</br>"
                texts += "已用：" + disk.inodes[1] + "</br>"
                texts += "可用：" + disk.inodes[2] + "</br>"
                texts += "Inode使用率：" + disk.inodes[3] + "</br>"
                texts += "<strong>容量信息</strong></br>"
                texts += "容量：" + disk.size[0] + "</br>"
                texts += "已用：" + disk.size[1] + "</br>"
                texts += "可用：" + disk.size[2] + "</br>"
                texts += "使用率：" + disk.size[3] + "</br>"
                $("#diskChart" + i).data('title',texts).hover(function () {
                    layer.tips($(this).data('title'), this, { time: 0, tips: [1, '#999'] });
                }, function(){
                    layer.closeAll('tips');
                })
            }
            _this.get_server_info(rdata);
            if(rdata.installed === false) bt.index.rec_install();
            if (rdata.user_info.status) {
                var rdata_data = rdata.user_info.data;
                bt.set_cookie('bt_user_info',JSON.stringify(rdata.user_info));
                $(".bind-user").html(rdata_data.username);
            }
            else {
                $(".bind-weixin a").attr("href", "javascript:;");
                $(".bind-weixin a").click(function () {
                    bt.msg({ msg: '请先绑定账号!', icon: 2 });
                })
            }
        })
        $('')
        setTimeout(function () { _this.get_index_list() },400)
        setTimeout(function () { _this.net.init() }, 500);
        setTimeout(function () { _this.iostat.init() }, 500);
        setTimeout(function () { _this.get_warning_list()}, 600);
        setTimeout(function () { _this.interval.start()},700);
        setTimeout(function () {
            bt.system.check_update(function (result) {
                index.update_badge(result);
            });
        }, 700)
    },
    get_server_info: function(info) {
        // bt.system.get_total(function (info){
        var memFree = info.memTotal - info.memRealUsed;
        if (memFree < 64) {
            $("#messageError").show();
            $("#messageError").append('<p><span class="glyphicon glyphicon-alert" style="color: #ff4040; margin-right: 10px;">' + lan.index.mem_warning + '</span> </p>')
        }

        if (info.isuser > 0) {
            $("#messageError").show();
            $("#messageError").append('<p><span class="glyphicon glyphicon-alert" style="color: #ff4040; margin-right: 10px;"></span>' + lan.index.user_warning + '<span class="c7 mr5" title="此安全问题不可忽略，请尽快处理" style="cursor:no-drop"> [不可忽略]</span><a class="btlink" href="javascript:setUserName();"> [立即修改]</a></p>')
        }

        if (info.isport === true) {
            $("#messageError").show();
            $("#messageError").append('<p><span class="glyphicon glyphicon-alert" style="color: #ff4040; margin-right: 10px;"></span>当前面板使用的是默认端口[8888]，有安全隐患，请到面板设置中修改面板端口!<span class="c7 mr5" title="此安全问题不可忽略，请尽快处理" style="cursor:no-drop"> [不可忽略]</span><a class="btlink" href="/config"> [立即修改]</a></p>')
        }
        var _system = info.system;
        $("#info").html(_system);
        $("#running").html(info.time);
        if (_system.indexOf("Windows") != -1) {
            $(".ico-system").addClass("ico-windows");
        }
        else if (_system.indexOf("CentOS") != -1) {
            $(".ico-system").addClass("ico-centos");
        }
        else if (_system.indexOf("Ubuntu") != -1) {
            $(".ico-system").addClass("ico-ubuntu");
        }
        else if (_system.indexOf("Debian") != -1) {
            $(".ico-system").addClass("ico-debian");
        }
        else if (_system.indexOf("Fedora") != -1) {
            $(".ico-system").addClass("ico-fedora");
        }
        else {
            $(".ico-system").addClass("ico-linux");
        }
        // })
    },
    
    /**
     * @description 渲染系统信息
     * @param rdata 接口返回值
     * 
    */
    reander_system_info:function(callback){
        var _this = this;
        bt.system.get_net(function (res){
            _this.chart_result = res
            // 动态添加磁盘，并赋值disk_view
            if(_this.chart_view.disk == undefined){
    	        for (var i = 0; i < res.disk.length; i++) {
    	            var diskHtml = "<li class='rank col-xs-6 col-sm-3 col-md-3 col-lg-2 mtb20 circle-box text-center'><div id='diskName" + i +"'></div><div class='chart-li' id='diskChart" + i +"'></div><div id='disk" + i +"'></div></li>";
    	            $("#systemInfoList").append(diskHtml);
    	            _this.disk_view.push(echarts.init(document.querySelector("#diskChart" + i)));
    	        }
            }
            
            // 负载
    		var loadCount = Math.round((res.load.one / res.load.max) * 100) > 100 ? 100 : Math.round((res.load.one / res.load.max) * 100);
    		loadCount = loadCount < 0 ? 0 : loadCount;
    		var loadInfo = _this.chart_color_active(loadCount);
    		
            // cpu
    		var cpuCount = res.cpu[0];
            var cpuInfo = _this.chart_color_active(cpuCount);
    		
            // 内存
    	    var memCount = Math.round((res.mem.memRealUsed / res.mem.memTotal) * 1000) / 10; // 返回 memRealUsed 占 memTotal 的百分比
    	    var memInfo = _this.chart_color_active(memCount);
            bt.set_cookie('memSize',res.mem.memTotal)
    	    
    	    // 磁盘
    	    var diskList = res.disk;
    	    var diskJson = [];
    		for (var i = 0; i < diskList.length; i++) {
    			var ratio = diskList[i].size[3];
    			ratio = parseFloat(ratio.substring(0, ratio.lastIndexOf("%")));
    			var diskInfo = _this.chart_color_active(ratio)
    
                diskJson.push(diskInfo)
                
    		}
    		
            // chart_json存储最新数据
    		_this.chart_json['load'] = loadInfo;
    	    _this.chart_json['cpu'] = cpuInfo;
    	    _this.chart_json['mem'] = memInfo;
    		_this.chart_json['disk'] = diskJson
            // 初始化 || 刷新
            if(_this.chart_view.disk == undefined) {
                _this.init_chart_view()
            } else {
                _this.set_chart_data()
            }
            $('.rank .titles').show()
            
            var net_key = bt.get_cookie('network_io_key');
            if(net_key){
                res.up = res.network[net_key].up;
                res.down = res.network[net_key].down;
                res.downTotal = res.network[net_key].downTotal;
                res.upTotal = res.network[net_key].upTotal;
                res.downPackets = res.network[net_key].downPackets;
                res.upPackets = res.network[net_key].upPackets;
                res.downAll = res.network[net_key].downTotal;
                res.upAll = res.network[net_key].upTotal;
            }
            var net_option = '<option value="all">全部</option>';
            $.each(res.network,function(k,v){
                var act = (k == net_key)?'selected':'';
                net_option += '<option value="'+k+'" '+act+'>'+k+'</option>';
            });
    
            $('select[name="network-io"]').html(net_option);
        
            
            //刷新流量
            $("#upSpeed").html(res.up.toFixed(2) + ' KB');
            $("#downSpeed").html(res.down.toFixed(2) + ' KB');
            $("#downAll").html(bt.format_size(res.downTotal));
            $("#upAll").html(bt.format_size(res.upTotal));
            index.net.add(res.up, res.down);


            var disk_key = bt.get_cookie('disk_io_key') || 'ALL', disk_io_data = res.iostat[disk_key || 'ALL'],mb = 1048576,ioTime = disk_io_data.write_time>disk_io_data.read_time?disk_io_data.write_time:disk_io_data.read_time
            $('#readBytes').html(bt.format_size(disk_io_data.read_bytes))
            $('#writeBytes').html(bt.format_size(disk_io_data.write_bytes))
            $('#diskIops').html((disk_io_data.read_count + disk_io_data.write_count) +' 次')
            $('#diskTime').html(ioTime +' ms').css({'color':ioTime > 100 && ioTime < 1000?'#ff9900':ioTime >= 1000?'red':'#0052d9'})

            index.iostat.add((disk_io_data.read_bytes / mb).toFixed(2), (disk_io_data.write_bytes / mb).toFixed(2),disk_io_data);

            
            var disk_option = '';
            $.each(res.iostat,function(k,v){
                disk_option += '<option value="'+k+'" '+ (k == disk_key?'selected':'') +'>'+ (k == 'ALL'?'全部':k) +'</option>';
            });
            $('select[name="disk-io"]').html(disk_option);

            if (index.net.table) index.net.table.setOption({ xAxis: { data: index.net.data.aData }, series: [{ name: lan.index.net_up, data: index.net.data.uData }, { name: lan.index.net_down, data: index.net.data.dData }] });
            if (index.iostat.table) index.iostat.table.setOption({ xAxis: { data: index.iostat.data.aData }, series: [{ name: '读取字节数', data: index.iostat.data.uData }, { name: '写入字节数', data: index.iostat.data.dData }] });
            if(callback) callback(res)
        });
    },
    /**
     * @description 渲染画布视图
     * 
    */
    init_chart_view:function(){
         // 所有图表对象装进chart_view
        this.chart_view['load'] = echarts.init(document.querySelector("#loadChart"))
        this.chart_view['cpu'] = echarts.init(document.querySelector("#cpuChart"))
        this.chart_view['mem'] = echarts.init(document.querySelector("#memChart"))
        this.chart_view['disk'] = this.disk_view
        
        // 图表配置项
        this.series_option = {
    		series: [{
    			type: 'gauge',
    			startAngle: 90,
    			endAngle: -270,
          animationDuration: 1500,
          animationDurationUpdate: 1000,
    			radius: '99%',
    			pointer: {
    				show: false
    			},
    			progress: {
    				show: true,
    				overlap: false,
    				roundCap: true,
    				clip: false,
    			    itemStyle: {
    				    borderWidth: 1,
    				    borderColor: '#0052d9'
    			    }
    			},
    			axisLine: {
    				lineStyle: {
    					width: 7,
    					color: [[0, "rgba(204,204,204,0.5)"], [1, "rgba(204,204,204,0.5)"]]
    				}
    			},
    			splitLine: {
    				show: false,
    				distance: 0,
    				length: 10
    			},
    			axisTick: {
    				show: false
    			},
    			axisLabel: {
    				show: false,
    				distance: 50
    			},
    			data: [{
    				value: 0,
    				detail: {
    					offsetCenter: ['0%', '0%']
    				},
    				itemStyle: {
    					color: '#0052d9',
    					borderColor: '#0052d9'
    				},
    			}],
    			detail: {
    				width: 50,
    				height: 15,
            lineHeight:15,
    				fontSize: 17,
    				color: '#0052d9',
    				formatter: '{value}%',
    				fontWeight:'normal'
    			}
    		}]
    	};
    	this.set_chart_data()
    },
    /**
     * @description 赋值chart的数据
     * 
    */
    set_chart_data:function(){
        this.chart_active("load")
    	this.chart_active("cpu")
    	if(!this.release){
            this.chart_active("mem")
        }
    	for(var i = 0; i < this.chart_view.disk.length; i++){
    	    this.series_option.series[0].data[0].value = this.chart_json.disk[i].val
    	    this.series_option.series[0].data[0].itemStyle.color = this.chart_json.disk[i].color
    	    this.series_option.series[0].data[0].itemStyle.borderColor = this.chart_json.disk[i].color
    	    this.series_option.series[0].progress.itemStyle.borderColor = this.chart_json.disk[i].color
    	    this.series_option.series[0].detail.color = this.chart_json.disk[i].color
    	    this.chart_view.disk[i].setOption(this.series_option, true)
    	    $("#disk" + i).text(this.chart_result.disk[i].size[1] + " / " + this.chart_result.disk[i].size[0])
    	    $("#diskName" + i).text(this.chart_result.disk[i].path)
    	}
    },
    /**
     * @description 赋值chart的数据
     * 
    */
    chart_active:function(name){
        // 图表数据
        this.series_option.series[0].data[0].value = this.chart_json[name].val
        this.series_option.series[0].data[0].itemStyle.color = this.chart_json[name].color
        this.series_option.series[0].data[0].itemStyle.borderColor = this.chart_json[name].color
    	this.series_option.series[0].progress.itemStyle.borderColor = this.chart_json[name].color
    	this.series_option.series[0].detail.color = this.chart_json[name].color
    	
    	this.chart_view[name].setOption(this.series_option, true)
    	
        // 文字
    	var val = ""
    	switch (name) {
    	    case 'load':
    	        val = this.chart_json[name].title
    	        break;
    	    case 'cpu':
    	        val = this.chart_result.cpu[1] + ' 核心'
    	        break;
    	    case 'mem':
    	        val = this.chart_result.mem.memRealUsed + " / " + this.chart_result.mem.memTotal + "(MB)"
    	        break;
    	}
    	
    	$("#" + name).text(val)
    },
    /**
     * @description 赋值chart的颜色
     * 
    */
    chart_color_active:function(number){
        var activeInfo = {};
    	for (var i = 0; i < this.load_config.length; i++) {
    		if (number >= this.load_config[i].val) {
    			activeInfo = JSON.parse(JSON.stringify(this.load_config[i]));
    			break;
    		} else if (number <= 30) {
    			activeInfo = JSON.parse(JSON.stringify(this.load_config[3]));
    			break;
    		}
    	}
        activeInfo.val = number;
    	return activeInfo;
    },
    

    
    
    get_index_list: function () {
        bt.soft.get_index_list(function (rdata) {
            var con = '';
            var icon = '';
            var rlen = rdata.length;
            var clickName = '';
            var setup_length = 0;
            for (var i = 0; i < rlen; i++) {
                if (rdata[i].setup) {
                    setup_length++;
                    if (rdata[i].admin) {
                        clickName = ' onclick="bt.soft.set_lib_config(\'' + rdata[i].name + '\',\'' + rdata[i].title + '\')"';
                    }
                    else {
                        clickName = 'onclick="soft.set_soft_config(\'' + rdata[i].name + '\')"';
                    }
                    var icon = rdata[i].name;
                    if (bt.contains(rdata[i].name, 'php-')) {
                        icon = 'php';
                        rdata[i].version = '';
                    }
                    var status = '';
                    if (rdata[i].status) {
                        status = '<span style="color:#0052d9" class="glyphicon glyphicon-play"></span>';
                    } else {
                        status = '<span style="color:red" class="glyphicon glyphicon-pause"></span>'
                    }
                    con += '<div class="col-sm-3 col-md-3 col-lg-3" data-id="' + rdata[i].name + '">\
							<span class="spanmove"></span>\
							<div '+ clickName + '>\
							<div class="image"><img width="48" src="/static/img/soft_ico/ico-'+ icon + '.png"></div>\
							<div class="sname">'+ rdata[i].title + ' ' + rdata[i].version + status + '</div>\
							</div>\
						</div>'
                }
            }
            $("#indexsoft").html(con);
            //软件位置移动
            var softboxsum = 12;
            var softboxcon = '';
            if (setup_length <= softboxsum) {
                for (var i = 0; i < softboxsum - setup_length; i++) {
                    softboxcon += '<div class="col-sm-3 col-md-3 col-lg-3 no-bg"></div>'
                }
                $("#indexsoft").append(softboxcon);
            }
            $("#indexsoft").dragsort({ dragSelector: ".spanmove", dragBetween: true, dragEnd: saveOrder, placeHolderTemplate: "<div class='col-sm-3 col-md-3 col-lg-3 dashed-border'></div>" });

            function saveOrder() {
                var data = $("#indexsoft > div").map(function () { return $(this).attr("data-id"); }).get();
                data = data.join('|');
                bt.soft.set_sort_index(data)
            };
        })
    },
    update_badge: function (result) {
        var link = $('#toUpdate a').text('更新');
        if (result && result.status === true && result.msg && result.msg.version) {
            $('<i></i>').attr('title', '发现新版本').css({
                display:'inline-block', width:7, height:7, borderRadius:'50%',
                background:'#dc3545', marginLeft:4, verticalAlign:'super'
            }).appendTo(link);
        }
    },
    check_update: function () {
        if (index.updating) return;
        var loader = bt.load('正在检查更新…');
        bt.system.check_update(function (result) {
            loader.close();
            var info = result && result.msg;
            if (!info || typeof info !== 'object' || !info.version || !info.current) {
                layer.msg('检查更新失败，请确认网络、离线模式和版本清单', {icon:2});
                return;
            }
            index.update_badge(result);
            var panel = $('<div class="pd20"></div>');
            var available = result.status === true;
            var date = info.uptime ? new Date(info.uptime * 1000).toLocaleString() : '未提供';
            $('<h4></h4>').css({color:'#18834b',margin:'0 0 16px'}).text(
                available ? '发现新版本 ' + info.version : '当前已是最新版本 ' + info.current
            ).appendTo(panel);
            $('<p></p>').text('当前版本 ' + info.current + '　·　最新版本 ' + info.version).appendTo(panel);
            $('<p class="c9"></p>').text('更新时间 ' + date).appendTo(panel);
            $('<strong></strong>').text('更新说明').appendTo(panel);
            $('<div></div>').css({whiteSpace:'pre-wrap',wordBreak:'break-word',maxHeight:220,
                overflow:'auto',padding:12,margin:'8px 0 16px',background:'#f6f8fa'})
                .text(info.updateMsg || '暂无更新说明').appendTo(panel);
            if (available) {
                $('<p class="c9"></p>').text('更新将备份被替换的文件并重启面板，请等待页面自动刷新。').appendTo(panel);
            }
            layer.open({
                type:1, title:'面板更新', area:'480px', shadeClose:false, content:panel.prop('outerHTML'),
                btn:available ? ['立即更新','取消'] : ['知道了'],
                yes:function (id) {
                    layer.close(id);
                    if (available) index.to_update(info.sha256);
                }
            });
        });
    },
    to_update: function (digest) {
        if (index.updating) return;
        index.updating = true;
        var loader = bt.load('正在校验、备份并更新面板…');
        bt.system.to_update(function (result) {
            loader.close();
            if (!result || result.status !== true || typeof result.msg !== 'string') {
                index.updating = false;
                var error = result && typeof result.msg === 'string' ? result.msg : '未确认更新结果，请刷新页面核对版本';
                layer.msg($('<span></span>').text(error).html(), {icon:2});
                return;
            }
            layer.msg('更新文件已写入，正在重启面板，请稍候…', {icon:1,time:8000});
            var tries = 0;
            function ready() {
                $.ajax({url:'/',type:'GET',cache:false,timeout:3000,dataType:'text'})
                    .done(function () { window.location.reload(); })
                    .fail(function () {
                        if (++tries < 30) setTimeout(ready, 2000);
                        else {
                            index.updating = false;
                            layer.msg('面板暂未就绪，请检查重启日志后刷新页面', {icon:2});
                        }
                    });
            }
            setTimeout(ready, 8000);
        }, digest);
    },
    re_panel: function () {
        layer.confirm(lan.index.rep_panel_msg, { title: lan.index.rep_panel_title, closeBtn: 2, icon: 3 }, function () {
            bt.system.rep_panel(function (rdata) {
                if (rdata.status) {
                    bt.msg({ msg: lan.index.rep_panel_ok, icon: 1 });
                    return;
                }
                bt.msg(rdata);
            })
        });
    },
    re_server: function () {
        bt.open({
            type: 1,
            title: '重启服务器或者面板',
            area: '330px',
            closeBtn: 2,
            shadeClose: false,
            content: '<div class="rebt-con"><div class="rebt-li"><a data-id="server" href="javascript:;">重启服务器</a></div><div class="rebt-li"><a data-id="panel" href="javascript:;">重启面板</a></div></div>'
        })
        setTimeout(function () {
            $('.rebt-con a').click(function () {
                var type = $(this).attr('data-id');
                switch (type) {
                    case 'panel':
                        layer.confirm(lan.index.panel_reboot_msg, { title: lan.index.panel_reboot_title, closeBtn: 2, icon: 3 }, function () {
                            var loading = bt.load();
                            interval_stop = true;
                            bt.system.reload_panel(function (rdata) {
                                loading.close();
                                bt.msg(rdata);
                            });
                            setTimeout(function () { window.location.reload(); }, 3000);
                        });
                        break;
                    case 'server':
                        var rebootbox = bt.open({
                            type: 1,
                            title: lan.index.reboot_title,
                            area: ['500px', '280px'],
                            closeBtn: 2,
                            shadeClose: false,
                            content: "<div class='bt-form bt-window-restart'>\
									<div class='pd15'>\
									<p style='color:red; margin-bottom:10px; font-size:15px;'>"+ lan.index.reboot_warning + "</p>\
									<div class='SafeRestart' style='line-height:26px'>\
										<p>"+ lan.index.reboot_ps + "</p>\
										<p>"+ lan.index.reboot_ps_1 + "</p>\
										<p>"+ lan.index.reboot_ps_2 + "</p>\
										<p>"+ lan.index.reboot_ps_3 + "</p>\
										<p>"+ lan.index.reboot_ps_4 + "</p>\
									</div>\
									</div>\
									<div class='bt-form-submit-btn'>\
										<button type='button' class='btn btn-danger btn-sm btn-reboot'>"+ lan.public.cancel + "</button>\
										<button type='button' class='btn btn-success btn-sm WSafeRestart' >"+ lan.public.ok + "</button>\
									</div>\
								</div>"
                        });
                        setTimeout(function () {
                            $(".btn-reboot").click(function () {
                                rebootbox.close();
                            })
                            $(".WSafeRestart").click(function () {
                                var body = '<div class="SafeRestartCode pd15" style="line-height:26px"></div>';
                                $(".bt-window-restart").html(body);
                                $(".SafeRestartCode").append("<p>" + lan.index.reboot_msg_1 + "</p>");
                                bt.pub.set_server_status_by("name="+bt.get_cookie('serverType')+"&type=stop", function (r1) {
                                    $(".SafeRestartCode p").addClass('c9');
                                    $(".SafeRestartCode").append("<p>" + lan.index.reboot_msg_2 + "...</p>");
                                    bt.pub.set_server_status_by("name=mysqld&type=stop", function (r2) {
                                        $(".SafeRestartCode p").addClass('c9');
                                        $(".SafeRestartCode").append("<p>" + lan.index.reboot_msg_3 + "...</p>");
                                        bt.system.root_reload(function (rdata) {
                                            $(".SafeRestartCode p").addClass('c9');
                                            $(".SafeRestartCode").append("<p>" + lan.index.reboot_msg_4 + "...</p>");
                                            var sEver = setInterval(function () {
                                                bt.system.get_total(function () {
                                                    clearInterval(sEver);
                                                    $(".SafeRestartCode p").addClass('c9');
                                                    $(".SafeRestartCode").append("<p>" + lan.index.reboot_msg_5 + "...</p>");
                                                    setTimeout(function () {
                                                        layer.closeAll();
                                                    }, 3000);
                                                })
                                            }, 3000);
                                        })
                                    })
                                })
                            })
                        }, 100)
                        break;
                }
            })
        }, 100)
    },
    open_log: function () {
        bt.open({
            type: 1,
            area: '640px',
            title: lan.index.update_log,
            closeBtn: 2,
            shift: 5,
            shadeClose: false,
            content: '<div class="DrawRecordCon"></div>'
        });
    },
    get_cloud_list: function () {
        $.post('/plugin?action=get_soft_list', { type: 8, p: 1, force: 1, cache: 1 }, function (rdata) {
          console.log("已成功从云端获取软件列表");
        });
    },
    // 获取安全风险列表
    get_warning_list:function(active,callback){
        var that = this,obj = {};
        if(active == true) obj = {force:1}
        bt.send('get_list','warning/get_list',obj,function(res){
            if(res.status !== false){
                that.warning_list = res;
                that.warning_num = res.risk.length;
                // $('.warning_num').css('color',(that.warning_num > 0?'red':'black')).html(that.warning_num);
                $('.warning_scan_ps').html(that.warning_num>0?('本次扫描共检测到风险项<i>'+ that.warning_num +'</i>个,请及时修复！'):'本次扫描检测无风险项，请继续保持！');
                if(callback) callback(res);
            }
        });
    },
    /**
     * @description 获取时间简化缩写
     * @param {Numbre} dateTimeStamp 需要转换的时间戳
     * @return {String} 简化后的时间格式
    */
    get_simplify_time:function(dateTimeStamp){
        if(dateTimeStamp === 0) return '刚刚';
        if(dateTimeStamp.toString().length == 10)  dateTimeStamp = dateTimeStamp * 1000
        var minute = 1000 * 60,hour = minute * 60,day = hour * 24,halfamonth = day * 15,month = day * 30,now = new Date().getTime(),diffValue = now - dateTimeStamp;  
        if(diffValue < 0) return  '刚刚';
        var monthC = diffValue / month,weekC = diffValue / (7 * day),dayC = diffValue / day,hourC = diffValue / hour,minC = diffValue / minute;  
        if(monthC >= 1) {  
            result = "" + parseInt(monthC) + "月前";  
        } else if(weekC >= 1) {  
            result = "" + parseInt(weekC) + "周前";  
        } else if(dayC >= 1) {  
            result = "" + parseInt(dayC) + "天前";  
        } else if(hourC >= 1) {  
            result = "" + parseInt(hourC) + "小时前";  
        } else if(minC >= 1) {  
            result = "" + parseInt(minC) + "分钟前";  
        } else{  
            result = "刚刚";  
        }     
        return result;
    },
    /**
     * @description 渲染安全模块视图
     * @return 无返回值
    */
    reader_warning_view:function(){
        var that = this;
        function reader_warning_list(data){
            var html = '',scan_time = '',arry =  [['risk','风险项'],['security','无风险项'],['ignore','已忽略项']],level = [['低危','#e8d544'],['中危','#E6A23C'],['高危','red']]
            bt.each(arry,function(index,item){
                var data_item = data[item[0]],data_title = item[1];
                html += '<li class="module_item '+ item[0] +'">'+
                        '<div class="module_head">'+
                            '<span class="module_title">'+ data_title +'</span>'+
                            '<span class="module_num">'+ data_item.length +'</span>'+
                            '<span class="module_cut_show">'+ (item[index] == 'risk' && that.warning_num > 0?'<i>点击折叠</i><span class="glyphicon glyphicon-menu-up" aria-hidden="false"></span>':'<i>查看详情</i><span class="glyphicon glyphicon-menu-down" aria-hidden="false"></span>') +'</span>'+
                        '</div>'+
                        (function(index,item){
                            var htmls = '<ul class="module_details_list '+ (item[0] == 'risk' && that.warning_num > 0?'active':'') +'">';
                            bt.each(data_item,function(indexs,items){
                                scan_time = items.check_time;
                                htmls += '<li class="module_details_item">'+
                                    '<div class="module_details_head">'+
                                        '<span class="module_details_title"><span title="'+ items.ps +'">'+ items.ps +'</span><i>（&nbsp;检测时间：'+ (that.get_simplify_time(items.check_time) || '刚刚') +'，耗时：'+ ( items.taking>1?( items.taking +'秒'):((items.taking * 1000).toFixed(2) +'毫秒')) +'&nbsp;，等级：'+                                         (function(level){
                                            var level_html = '';
                                            switch(level){
                                                case 3:
                                                    level_html += '<span style="color:red">高危</span>';
                                                break;
                                                case 2:
                                                    level_html += '<span style="color:#E6A23C">中危</span>';
                                                break;
                                                case 1:
                                                    level_html += '<span style="color:#e8d544">低危</span>';
                                                break;
                                            }
                                            return level_html;
                                        }(items.level))+'）</i></span>'+
                                        '<span class="operate_tools">'+ (item[0] != 'security'?('<a href="javascript:;" class="btlink cut_details">详情</a>&nbsp;&nbsp;|&nbsp;&nbsp;<a href="javascript:;" data-model="'+ items.m_name +'" data-title="'+ items.title +'" '+ (item[0]=='ignore'?'class=\"btlink\"':'') +' data-type="'+item[0]+'">'+ (item[0] != 'ignore'?'忽略':'移除忽略') +'</a>&nbsp;&nbsp;|&nbsp;&nbsp;<a href="javascript:;" class="btlink" data-model="'+ items.m_name +'" data-title="'+ items.title +'">检测</a>'):'<a href="javascript:;" class="btlink cut_details">详情</a>') +'</span>' +
                                    '</div>'+
                                    '<div class="module_details_body">'+
                                        '<div class="module_details_line">'+
                                            '<div class="module_details_block"><span class="line_title">检测类型：</span><span class="line_content">'+ items.title +'</span></div>'+
                                            '<div class="module_details_block"><span class="line_title">风险等级：</span><span class="line_content" style="color:'+ level[items.level-1][1] +'">'+ level[items.level-1][0] +'</span></div>'+
                                        '</div>'+
                                        '<div class="module_details_line"><span class="line_title">风险描述：</span><span class="line_content">'+ items.msg +'</span></div>'+
                                        '<div class="module_details_line"><span class="line_title">'+ (item[0] != 'security'?'解决方案：':'配置建议') +'</span><span class="line_content">'+ 
                                        (function(){
                                            var htmlss = '';
                                            bt.each(items.tips,function(indexss,itemss){
                                                htmlss +='<i>'+ (indexss+1) +'、'+ itemss  +'</i></br>';
                                            });
                                            return htmlss;
                                        }()) +'</span></div>'+
                                        (items.help != ''?('<div class="module_details_line"><span class="line_title">帮助文档：</span><span class="line_content"><a href="'+ items.help +'" target="_blank" class="btlink">'+items.help +'</span></div>'):'') +
                                    '</div>'+
                                '</li>';
                            });
                            htmls += '</ul>';
                            return htmls;
                        }(index,item))
                    +'</li>'
            });
            $('.warning_scan_body').html(html);
            $('.warning_scan_time').html('检测时间：&nbsp;'+ bt.format_data(scan_time));
        }
        bt.open({
            type:'1',
            title:'安全风险',
            area:['750px','700px'],
            skin:'warning_scan_view',
            content:'<div class="warning_scan_view">'+
                '<div class="warning_scan_head">'+
                    '<span class="warning_scan_ps">'+ (that.warning_num>0?('本次扫描共检测到风险项<i>'+ that.warning_num +'</i>个,请及时修复！'):'本次扫描检测无风险项，请继续保持！') +'</span>'+
                    '<span class="warning_scan_time"></span>'+
                    '<button class="warning_again_scan">重新检测</button>'+
                '</div>'+
                '<ol class="warning_scan_body"></ol>'+
            '</div>',
            success:function(){
                $('.warning_again_scan').click(function(){
                     var loadT = layer.msg('正在重新检测安全风险，请稍后...',{icon:16});
                    that.get_warning_list(true,function(){
                        layer.msg('扫描成功',{icon:1});
                        reader_warning_list(that.warning_list);
                    });
                });
                $('.warning_scan_body').on('click','.module_item .module_head',function(){
                    var _parent = $(this).parent(),_parent_index = _parent.index(),_list = $(this).next();
                    if(parseInt($(this).find('.module_num').text()) > 0){
                        if(_list.hasClass('active')){
                            _list.css('height',0);
                            $(this).find('.module_cut_show i').text('查看详情').next().removeClass('glyphicon-menu-up').addClass('glyphicon-menu-down');
                            setTimeout(function(){  
                                _list.removeClass('active').removeAttr('style');
                            },500);
                        }else{
                            $(this).find('.module_cut_show i').text('点击折叠').next().removeClass('glyphicon-menu-down').addClass('glyphicon-menu-up');
                            _list.addClass('active');
                            var details_list = _list.parent().siblings().find('.module_details_list');
                            details_list.removeClass('active');
                            details_list.prev().find('.module_cut_show i').text('查看详情').next().removeClass('glyphicon-menu-up').addClass('glyphicon-menu-down')
                        }
                    }
                });
                $('.warning_scan_body').on('click','.operate_tools a',function(){
                    var index = $(this).index(),data = $(this).data();
                    switch(index){
                        case 0:
                            if($(this).hasClass('active')){
                                $(this).parents('.module_details_head').next().hide();
                                $(this).removeClass('active').text('详情');
                            }else{
                                var item = $(this).parents('.module_details_item'),indexs = item.index();
                                $(this).addClass('active').text('折叠');
                                item.siblings().find('.module_details_body').hide();
                                item.siblings().find('.operate_tools a:eq(0)').removeClass('active').text('详情');
                                $(this).parents('.module_details_head').next().show();
                                $('.module_details_list').scrollTop(indexs * 41);
                            }
                        break;
                        case 1:
                            if(data.type != 'ignore'){
                                bt.confirm({title:'忽略风险',msg:'是否忽略【'+ data.title +'】风险,是否继续?'},function(){
                                    that.warning_set_ignore(data.model,function(res){
                                        that.get_warning_list(false,function(){
                                            bt.msg(res)
                                            reader_warning_list(that.warning_list);
                                        });
                                    });
                                }); 
                            }else{
                                that.warning_set_ignore(data.model,function(res){
                                    that.get_warning_list(false,function(){
                                        bt.msg(res)
                                        reader_warning_list(that.warning_list);
                                        setTimeout(function(){
                                            $('.module_item.ignore').click();
                                        },100)
                                    });
                                });  
                            }
                        break;
                        case 2:
                            that.waring_check_find(data.model,function(res){
                                that.get_warning_list(false,function(){
                                    bt.msg(res)
                                    reader_warning_list(that.warning_list);
                                });
                            });
                        break;
                    }
                });
                reader_warning_list(that.warning_list);
            }
        })
    },
    /**
     * @description 安全风险指定模块检查
     * @param {String} model_name 模块名称
     * @param {Function} callback 成功后的回调
     * @return 无返回值
    */
    waring_check_find:function(model_name,callback){
        var loadT = layer.msg('正在检测指定模块，请稍后...',{icon:16,time:0});
        bt.send('check_find','warning/check_find',{m_name:model_name},function(res){
            bt.msg(res);
            if(res.status !== false){
                if(callback) callback(res);
            }
        });
        
    },

    /**
     * @description 安全风险指定模块是否忽略
     * @param {String} model_name 模块名称
     * @param {Function} callback 成功后的回调
     * @return 无返回值
    */
    warning_set_ignore:function(model_name,callback){
        var loadT = layer.msg('正在设置模块状态，请稍后...',{icon:16,time:0});
        bt.send('set_ignore','warning/set_ignore',{m_name:model_name},function(res){
            bt.msg(res);
            if(res.status !== false){
                if(callback) callback(res);
            }
        });
    }
}
index.get_init();
index.consultancy_services()
//setTimeout(function () { index.get_cloud_list() }, 800);