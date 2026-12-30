package;

import flixel.FlxG;
import flixel.FlxGame;
import flixel.FlxSprite;
import flixel.FlxState;
import js.Browser;
import js.lib.Uint8Array;
import lime.graphics.RenderContext;
import logworld.LogCamera;
import logworld.LogGroundShader;
import logworld.WorldSprite;
import openfl.display.BitmapData;
import openfl.display.Sprite;

class ParallaxCheck extends Sprite
{
	public function new()
	{
		super();
		addChild(new FlxGame(1920, 1080, CheckState, 60, 60, true));
	}
}

private class CheckState extends FlxState
{
	static inline var SIZE = 2048;
	static inline var BOX = 64;
	// Same proportions as LogGroundShader.FOG_R/G/B, scaled to byte values.
	static inline var RED = 150;
	static inline var GREEN = 160;
	static inline var BLUE = 145;
	final pixels = new Uint8Array(BOX * BOX * 4);
	final zooms = [0.75, 1.0, 1.25];
	final anchors = [
		{name: "focus", x: 0, forward: 0},
		{name: "mid", x: -480, forward: 400},
		{name: "far", x: 540, forward: 760},
		{name: "horizon-left", x: -320, forward: 1100},
		{name: "horizon-right", x: 320, forward: 1140}
	];
	final injection = Browser.location.search;
	final results = [];
	var shader:LogGroundShader;
	var sprite:WorldSprite;
	var frame = 0;
	var pending = false;

	override function create():Void
	{
		super.create();
		FlxG.autoPause = false;
		FlxG.mouse.visible = false;
		LogCamera.focusX = 1024;
		LogCamera.focusY = 1536;
		var map = new BitmapData(SIZE, SIZE, false, 0);
		// Two signed ramps meet at the anchor. Its RGB ratio matches the shader's
		// fog, so mixing in fog preserves both zero crossings. Texels span [i, i+1].
		for (a in anchors)
		{
			var wx = Std.int(LogCamera.focusX) + a.x;
			var wy = Std.int(LogCamera.focusY) - a.forward;
			// A screen pixel spans more texels near the horizon. Keep that ramp linear for longer.
			var slope = a.forward > 1000 ? 2 : 8;
			for (y in -64...64)
			{
				var green = channel(GREEN + (y + 0.5) * slope);
				for (x in -64...64)
				{
					var red = channel(RED + (x + 0.5) * 8);
					map.setPixel(wx + x, wy + y, (red << 16) | (green << 8) | BLUE);
				}
			}
		}

		shader = new LogGroundShader(SIZE, SIZE);
		var ground = new FlxSprite().loadGraphic(map);
		ground.setGraphicSize(FlxG.width, FlxG.height);
		ground.updateHitbox();
		ground.setPosition(0, 0);
		ground.scrollFactor.set(0, 0);
		ground.antialiasing = true;
		ground.shader = shader;
		add(ground);
		// Use the sprite's actual projection, but don't paint over its ground marker.
		sprite = new WorldSprite(0, 0, new BitmapData(1, 1), 1, 1);
		FlxG.stage.window.onRender.add(readFrame, false, -1);
	}

	static inline function channel(value:Float):Int
		return Std.int(Math.max(0, Math.min(255, value)));

	override function draw():Void
	{
		LogCamera.curved = frame >= zooms.length;
		LogCamera.zoom = zooms[frame % zooms.length];
		LogCamera.refresh();
		shader.sync();
		if (injection == "?radius")
			shader.setFloat("uRadius", LogCamera.radius + 80);
		super.draw();
		pending = true;
	}

	// OpenFL has submitted this frame, but the browser hasn't discarded its back buffer yet.
	function readFrame(context:RenderContext):Void
	{
		if (!pending)
			return;
		pending = false;
		var gl = context.webgl;
		if (gl == null)
			return finish("WebGL unavailable");
		for (a in anchors)
		{
			// The flat plane has no finite horizon and these two points leave the viewport.
			if (!LogCamera.curved && a.forward > 1000)
				continue;
			sprite.setGroundPosition(LogCamera.focusX + a.x, LogCamera.focusY - a.forward);
			sprite.refreshProjection();
			var p = sprite.proj;
			if (injection == "?sprite" && a.name == "mid")
				p.sx += 1;
			var left = Math.floor(p.sx) - (BOX >> 1);
			var top = Math.floor(p.sy) - (BOX >> 1);
			gl.readPixels(left, FlxG.height - top - BOX, BOX, BOX, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
			if (gl.getError() != gl.NO_ERROR)
				return finish("WebGL readback failed");
			var y = crossing(BOX >> 1, true);
			var x = Math.NaN;
			if (Math.isFinite(y))
			{
				var row = Math.floor(y);
				var x0 = crossing(row, false);
				var x1 = crossing(row + 1, false);
				x = x0 + (x1 - x0) * (y - row);
			}
			results.push({mode: LogCamera.curved ? "curved" : "flat", zoom: LogCamera.zoom, anchor: a.name,
				cpu: [p.sx, p.sy], gpu: [left + x + 0.5, top + y + 0.5]});
		}
		if (++frame == 2 * zooms.length)
			finish(results);
	}

	// Interpolate between pixel centres, first down a column, then across the two
	// bracketing rows. The second interpolation accounts for shear near the horizon.
	function crossing(fixed:Int, vertical:Bool):Float
	{
		var prev = Math.NaN;
		for (i in 0...BOX)
		{
			var x = vertical ? fixed : i;
			var y = vertical ? i : fixed;
			var k = 4 * ((BOX - 1 - y) * BOX + x);
			var b = pixels[k + 2];
			// Sky and fog on the black background never exceed 37 blue.
			var v:Float = vertical ? pixels[k + 1] * BLUE - b * GREEN : pixels[k] * BLUE - b * RED;
			if (b < 60)
				v = Math.NaN;
			if (prev < 0 && v >= 0)
				return i - v / (v - prev);
			prev = v;
		}
		return Math.NaN;
	}

	function finish(value:Dynamic):Void
	{
		FlxG.stage.window.onRender.remove(readFrame);
		Browser.window.fetch("/result", {method: "POST", body: haxe.Json.stringify(value)});
	}
}
